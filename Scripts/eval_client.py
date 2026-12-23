#!/usr/bin/env python3
"""Serves a Scripts/eval.sh run to the on-device eval client
(Vime/Testing/ZhEvalRunner.swift) over the local network, launches the client
on each device, and follows the results live. Not meant to be called by hand.

    eval_client.py RUN_DIR DEVICE... --per N --total N [--variants SPEC |
                   --variants-file FILE] [--record SPEC] [--window S]
                   [--resume] [--sim] [--host ADDR] [--port N]

Variants (see Vime/Testing/ZhEvalRunner.swift for the groups):

    --variants "base=;wide=generation.leadMargin=4,correction.penalties.swap=0.8"
    --variants "a=session.languageModel=false;b=knobs.zh.newGate=1,search.beam=24"
    --variants-file variants.json   [{"name": "a", "generation": {...}, "knobs": {...}}, ...]

`;` separates variants and `,` settings; a setting is group.field[.sub]=value
(knobs.NAME for EvalKnobs). The older short keys (lambda, margin, c_swap, ...)
still work. Values: true/false, numbers, inf/-inf, or text. --record
"top=10,generated=5,pool=false" sets what each result line keeps.

The Mac listens on --port (default 8765) and tells each client its address,
by default the Mac's Wi-Fi address (127.0.0.1 for --sim). Shard i, cases
[i*N, (i+1)*N) of RUN_DIR/cases.json, goes to the i-th device:

    GET  /job     the shard's cases, the variants, the window, and the
                  "id|variant" pairs already received (a resumed run skips them)
    POST /result  one result line; appended to RUN_DIR/out_<start>.jsonl
    POST /event   {"finished": true} or {"error": ...} when the client ends

Every request carries the shard and a random token made for this run. The
lines hold corpus sentences and stay in RUN_DIR. A progress line with counts
and running top-1 rates (never case text) goes to stderr every --every
seconds. A shard that reports an error, never asks for its job, or sends no
result for --stall seconds fails the run, and the failure is reported at
once. With variants the lines are split into RUN_DIR/variants/<name>/, each a
run folder eval_report.py can read.
"""
import argparse
import http.server
import json
import os
import secrets
import shutil
import subprocess
import sys
import threading
import time
import urllib.parse

BUNDLE = "com.Voltline.Vime"


SHORT_KEYS = {
    "lambda": "generation.rescoreWeight", "unified": "generation.unified", "ufull": "generation.unifiedFullSyllables",
    "tguard": "generation.toleranceGuard", "pool": "generation.rimePool", "sp": "generation.tokenBonus",
    "margin": "generation.leadMargin", "fmargin": "generation.fullLeadMargin", "secondary": "generation.secondaryMargin",
    "c_swap": "correction.penalties.swap", "c_nb": "correction.penalties.neighbour", "c_drop": "correction.penalties.drop",
    "c_ins": "correction.penalties.insert", "c_lead": "correction.leadMargin", "c_lead_partial": "correction.partialLeadMargin",
    "c_show": "correction.showMargin", "c_slack": "correction.slack", "c_per": "correction.perSpelling",
    "c_limit": "correction.spellingLimit",
}
INSERTION_LETTERS = "aeiouhngrbcdfjklmpqstvwxyz"


def value_of(text):
    if text in ("true", "false"):
        return text == "true"
    if text in ("inf", "-inf", "nan"):
        return text  # the client's decoder reads these strings as numbers
    for kind in (int, float):
        try:
            return kind(text)
        except ValueError:
            pass
    return text  # inf, -inf, or text such as sentenceInsertions


def parse_variants(spec):
    """`name=group.field=value,...;name=...` as variant objects."""
    variants = []
    for part in filter(None, spec.split(";")):
        name, _, settings = part.partition("=")
        variant = {"name": name}
        for setting in filter(None, settings.split(",")):
            key, sep, text = setting.partition("=")
            if not sep:
                sys.exit(f"Setting {setting!r} in {name} needs =value")
            if key == "c_letters":
                key, text = "spelling.sentenceInsertions", INSERTION_LETTERS[: int(text)]
            key = SHORT_KEYS.get(key, key)
            if key.startswith("knobs."):
                variant.setdefault("knobs", {})[key[len("knobs."):]] = value_of(text)
                continue
            path = key.split(".")
            if len(path) < 2:
                sys.exit(f"Setting {key!r} in {name}: use group.field (generation, correction, search, spelling, session, knobs)")
            node = variant.setdefault(path[0], {})
            for step in path[1:-1]:
                node = node.setdefault(step, {})
            node[path[-1]] = value_of(text)
        variants.append(variant)
    return variants or [{"name": "default"}]


def check_variants(variants):
    names = [v.get("name", "") for v in variants]
    for name in names:
        if not name or not all(c.isascii() and (c.isalnum() or c in "-_") for c in name):
            sys.exit(f"Variant name {name!r} must be letters, digits, - or _")
    if len(set(names)) != len(names):
        sys.exit("Variant names must differ")
    return variants


def variant_names(args):
    return [v["name"] for v in args.variant_list]


def wifi_address():
    for interface in ("en0", "en1"):
        address = subprocess.run(["ipconfig", "getifaddr", interface], capture_output=True, text=True).stdout.strip()
        if address:
            return address
    sys.exit("No Wi-Fi address on this Mac; pass --host (VIME_EVAL_HOST)")


class Shard:
    def __init__(self, index, device, cases, start, args):
        self.index, self.device, self.cases, self.start = index, device, cases, start
        self.path = os.path.join(args.run, f"out_{start}.jsonl")
        self.done = set()
        if args.resume and os.path.exists(self.path):
            for line in open(self.path):
                row = json.loads(line)
                self.done.add(f"{row['id']}|{row.get('variant', 'default')}")
        else:
            open(self.path, "w").close()
        self.expected = len(cases) * len(args.variant_list) - len(self.done)
        self.rows = 0
        self.hits = {}  # variant -> [cases, keyboard top-1, generation top-1]
        self.asked = False
        self.finished = False
        self.error = None
        self.last = time.time()
        self.lock = threading.Lock()

    def add(self, row):
        key = f"{row['id']}|{row.get('variant', 'default')}"
        with self.lock:
            self.last = time.time()
            if key in self.done:
                return
            self.done.add(key)
            with open(self.path, "a") as out:
                out.write(json.dumps(row, ensure_ascii=False) + "\n")
            self.rows += 1
            counts = self.hits.setdefault(row.get("variant", "default"), [0, 0, 0])
            counts[0] += 1
            counts[1] += row["text"] in row["prod"][:1]
            counts[2] += row["text"] in row["gen"][:1]


def handler(shards, token, args):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def shard(self):
            query = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            if query.get("token", [""])[0] != token:
                return None
            index = int(query.get("shard", ["-1"])[0])
            return shards[index] if 0 <= index < len(shards) else None

        def reply(self, status, body=b""):
            self.send_response(status)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            shard = self.shard()
            if not shard or urllib.parse.urlparse(self.path).path != "/job":
                return self.reply(404)
            shard.asked = True
            shard.last = time.time()
            job = {"cases": shard.cases, "variants": args.variant_list, "window": args.window,
                   "record": args.record_options, "done": sorted(shard.done)}
            self.reply(200, json.dumps(job, ensure_ascii=False).encode())

        def do_POST(self):
            shard = self.shard()
            path = urllib.parse.urlparse(self.path).path
            if not shard or path not in ("/result", "/event"):
                return self.reply(404)
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if path == "/result":
                shard.add(body)
            elif "defaults" in body:
                save_knobs(args, defaults=body["defaults"])
            elif body.get("finished"):
                save_knobs(args, knobs=body.get("knobs", {}))
                shard.finished = True
            else:
                shard.error = body.get("error", "the client failed")
            self.reply(200)

    return Handler


KNOBS_LOCK = threading.Lock()


def save_knobs(args, defaults=None, knobs=None):
    """knobs.json: the shipped value of every settable field, and every
    EvalKnobs knob the build read, with its default."""
    path = os.path.join(args.run, "knobs.json")
    with KNOBS_LOCK:
        saved = json.load(open(path)) if os.path.exists(path) else {"defaults": {}, "knobs": {}}
        if defaults:
            saved["defaults"] = defaults
        if knobs:
            saved["knobs"].update(knobs)
        json.dump(saved, open(path, "w"), indent=1, sort_keys=True)


def launch(shard, server, token, args):
    env = {"VIMEEVAL_SERVER": server, "VIMEEVAL_SHARD": str(shard.index), "VIMEEVAL_TOKEN": token}
    log = open(os.path.join(args.run, f"log_{shard.start}.txt"), "w")
    if args.mac:
        # Headless on this Mac: the engine's test bundle, one process per shard.
        child = dict(os.environ, VIME_RESOURCES=args.resources, **env)
        command = ["xcrun", "xctest", "-XCTest", "VimeCoreTests.HeadlessEvalTests/testShard", args.mac]
        shard.process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT, env=child)
        return
    if args.sim:
        child = dict(os.environ, **{f"SIMCTL_CHILD_{k}": v for k, v in env.items()})
        command = ["xcrun", "simctl", "launch", "--terminate-running-process", shard.device, BUNDLE]
    else:
        child = None
        command = ["xcrun", "devicectl", "device", "process", "launch", "--device", shard.device,
                   "--terminate-existing", "--environment-variables", json.dumps(env), BUNDLE]
    result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, env=child)
    if result.returncode != 0:
        shard.error = f"launch failed; see log_{shard.start}.txt"


def progress(shards, started):
    done = sum(s.rows for s in shards)
    expected = sum(s.expected for s in shards)
    elapsed = time.time() - started
    eta = f", about {int((expected - done) * elapsed / done / 60) + 1} min left" if done and expected > done else ""
    merged = {}
    for s in shards:
        for name, counts in s.hits.items():
            m = merged.setdefault(name, [0, 0, 0])
            for i in range(3):
                m[i] += counts[i]
    rates = "  ".join(f"{name}: keyboard {c[1] / c[0]:.1%} gen {c[2] / c[0]:.1%}" for name, c in merged.items() if c[0])
    print(f"[{int(elapsed // 60)}:{int(elapsed % 60):02d}] {done}/{expected} results{eta}  {rates}",
          file=sys.stderr, flush=True)


def split_variants(args):
    names = variant_names(args)
    if names == ["default"]:
        return
    for name in names:
        folder = os.path.join(args.run, "variants", name)
        os.makedirs(folder, exist_ok=True)
        shutil.copyfile(os.path.join(args.run, "cases.json"), os.path.join(folder, "cases.json"))
    for entry in sorted(os.listdir(args.run)):
        if not (entry.startswith("out_") and entry.endswith(".jsonl")):
            continue
        outputs = {name: open(os.path.join(args.run, "variants", name, entry), "w") for name in names}
        for line in open(os.path.join(args.run, entry)):
            row = json.loads(line)
            if row.get("variant", "default") in outputs:
                outputs[row.get("variant", "default")].write(line)
        for handle in outputs.values():
            handle.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("run")
    parser.add_argument("devices", nargs="+")
    parser.add_argument("--per", type=int, required=True)
    parser.add_argument("--total", type=int, required=True)
    parser.add_argument("--variants", default="")
    parser.add_argument("--variants-file", default="")
    parser.add_argument("--record", default="")
    parser.add_argument("--window", type=float, default=0.3)
    parser.add_argument("--resume", action="store_true")
    parser.add_argument("--sim", action="store_true")
    parser.add_argument("--mac", default="", help="the engine test bundle (VimeCoreTests.xctest), built with VIME_EVAL")
    parser.add_argument("--resources", default="", help="--mac: the app's resource folder")
    parser.add_argument("--host", default=os.environ.get("VIME_EVAL_HOST", ""))
    parser.add_argument("--port", type=int, default=int(os.environ.get("VIME_EVAL_PORT", "8765")))
    parser.add_argument("--every", type=float, default=30)
    parser.add_argument("--stall", type=float, default=300)
    parser.add_argument("--first-contact", type=float, default=240)
    args = parser.parse_args()
    if args.variants and args.variants_file:
        sys.exit("Pass --variants or --variants-file, not both")
    args.variant_list = check_variants(json.load(open(args.variants_file)) if args.variants_file
                                       else parse_variants(args.variants))
    args.record_options = {k: value_of(v) for k, _, v in
                           (item.partition("=") for item in filter(None, args.record.split(",")))}
    json.dump(args.variant_list, open(os.path.join(args.run, "variants.json"), "w"), indent=1)

    cases = json.load(open(os.path.join(args.run, "cases.json")))
    shards = [Shard(i, device, cases[i * args.per:(i + 1) * args.per], i * args.per, args)
              for i, device in enumerate(args.devices) if i * args.per < args.total]
    token = secrets.token_hex(16)
    local = args.sim or bool(args.mac)
    host = args.host or ("127.0.0.1" if local else wifi_address())
    server = http.server.ThreadingHTTPServer(("127.0.0.1" if local else "0.0.0.0", args.port),
                                             handler(shards, token, args))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    address = f"http://{host}:{args.port}"
    print(f"serving the run at {address}", file=sys.stderr, flush=True)

    started = time.time()
    for shard in shards:
        launch(shard, address, token, args)
    reported = set()
    next_progress = started + args.every
    while not all(s.finished or s.error for s in shards):
        time.sleep(1)
        now = time.time()
        for s in shards:
            if s.finished or s.error:
                continue
            process = getattr(s, "process", None)
            if process is not None and process.poll() is not None and not s.finished:
                time.sleep(1)  # the finish event may still be in flight
                if not s.finished:
                    s.error = f"the test process exited ({process.returncode}); see log_{s.start}.txt"
                continue
            if not s.asked and now - started > args.first_contact:
                s.error = (f"never asked for its job in {int(args.first_contact)} s: is the device on this Mac's "
                           f"network ({host}), and is local network access allowed for Vime?")
            elif s.asked and now - s.last > args.stall:
                s.error = f"no result for {int(args.stall)} s"
        for s in shards:
            if s.error and s.index not in reported:
                reported.add(s.index)
                print(f"SHARD FAILED on {s.device} (start {s.start}): {s.error}", file=sys.stderr, flush=True)
        if now >= next_progress:
            progress(shards, started)
            next_progress = now + args.every
    server.shutdown()
    progress(shards, started)
    split_variants(args)
    sys.exit(1 if any(s.error for s in shards) else 0)


if __name__ == "__main__":
    main()

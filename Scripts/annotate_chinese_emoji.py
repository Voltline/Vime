#!/usr/bin/env python3
"""Ask DeepSeek for everyday Chinese words for emoji, then review every pair blind.

    export DEEPSEEK_API_KEY=...        # in your own shell; never in a file
    python3 Scripts/annotate_chinese_emoji.py annotations-zh.json annotationsDerived-zh.json

Two passes over the emoji catalog (Shared/Resources/EmojiCatalog.json):

  propose  For batches of emoji, give the English name and CLDR's Chinese
           keywords, and ask for more words people actually type for it
           (烟 → 🚬, 破防 → 😭).
  review   Every word–emoji pair, the proposed ones and those
           ChineseEmojiHans.tsv already ships, shuffled and without saying
           where it came from, is scored 0–3: 3 the emoji people mean by the
           word, 2 a good fit, 1 loose, 0 wrong or unfit to offer.

The result, Scripts/chinese_emoji_review.tsv (word, emoji, score, source), feeds
Scripts/generate_chinese_emoji.py --review. Rebuilding can surface CLDR pairs
that were below the top three; run this again and only those are asked, since
every reply is cached (--cache), and pairs the output already scores are kept.

Only public emoji names and keywords are sent. --mock answers locally, to try
the pipeline without a key; --emoji N limits a trial run to the first N emoji.
"""
import argparse
import concurrent.futures
import hashlib
import json
import os
import random
import re
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("annotations", type=Path, help="cldr-json annotations zh")
parser.add_argument("derived", type=Path, help="cldr-json annotationsDerived zh")
parser.add_argument("--catalog", type=Path, default=Path("Shared/Resources/EmojiCatalog.json"))
parser.add_argument("--shipped", type=Path, default=Path("Shared/Resources/ChineseEmojiHans.tsv"))
parser.add_argument("--output", type=Path, default=Path("Scripts/chinese_emoji_review.tsv"))
parser.add_argument("--cache", type=Path, default=Path.home() / "Library/Caches/Vime/emoji-annotate")
parser.add_argument("--base-url", default="https://api.deepseek.com")
parser.add_argument("--model", default="deepseek-flash")
parser.add_argument("--key-env", default="DEEPSEEK_API_KEY")
parser.add_argument("--thinking", action="store_true", help="enable thinking (slower, maybe better)")
parser.add_argument("--jobs", type=int, default=8)
parser.add_argument("--propose-batch", type=int, default=25)
parser.add_argument("--review-batch", type=int, default=60)
parser.add_argument("--emoji", type=int, help="only the first N emoji (trial run)")
parser.add_argument("--mock", action="store_true", help="answer locally; no network")
parser.add_argument("--cached-only", action="store_true", help="use cached replies only; no network")
args = parser.parse_args()

skin = re.compile("[\U0001F3FB-\U0001F3FF]")
flag = re.compile("[\U0001F1E6-\U0001F1FF\U000E0061-\U000E007A]")
han = re.compile(r"[㐀-鿿]")

# --- inputs -----------------------------------------------------------------

catalog = json.loads(args.catalog.read_text(encoding="utf-8"))
names = {}
for group in catalog["groups"]:
    for item in group["items"]:
        text = item["text"]
        # Flags come from their place names; skin tones share the base emoji's words.
        if not skin.search(text) and not flag.search(text):
            names.setdefault(text, item["name"])

cldr = {}
for path, key in ((args.annotations, "annotations"), (args.derived, "annotationsDerived")):
    for text, entry in json.loads(path.read_text(encoding="utf-8"))[key]["annotations"].items():
        for spelling in (text, text + "️"):
            if spelling in names:
                words = set(entry.get("default", [])) | set(entry.get("tts", []))
                cldr.setdefault(spelling, set()).update(w for w in words if han.search(w))

emoji_list = list(names)[: args.emoji] if args.emoji else list(names)

shipped = []
for line in args.shipped.read_text(encoding="utf-8").splitlines():
    if line.startswith("#") or "\t" not in line:
        continue
    word, found = line.split("\t")
    shipped += [(word, e) for e in found.split(" ") if e in names]

# --- model calls ------------------------------------------------------------

offline = args.mock or args.cached_only
key = None if offline else os.environ.get(args.key_env)
if not offline and not key:
    sys.exit(f"Set {args.key_env} in your shell first (or pass --mock).")
args.cache.mkdir(parents=True, exist_ok=True)


def mock(messages):
    """Shaped like the real replies, from the request itself."""
    request = json.loads(messages[-1]["content"].split("\n", 1)[1])
    if "pairs" in request:
        return {"scores": [{"i": p["i"], "score": 3 if len(p["word"]) <= 2 else 1} for p in request["pairs"]]}
    return {"items": [{"emoji": e["emoji"], "words": ["测试" + "一二三四五六七"[len(e["name"]) % 7]]} for e in request["emoji"]]}


class Refused(Exception):
    """The API turned the key or the request down (no balance, bad key): no use retrying."""


refused = []


def ask(system, payload):
    if refused:
        raise Refused(refused[0])
    messages = [{"role": "system", "content": system},
                {"role": "user", "content": "JSON:\n" + json.dumps(payload, ensure_ascii=False)}]
    body = {"model": args.model, "messages": messages, "response_format": {"type": "json_object"}, "stream": False}
    if args.thinking:
        body.update(thinking={"type": "enabled"}, reasoning_effort="high")
    digest = hashlib.sha256(json.dumps(body, sort_keys=True, ensure_ascii=False).encode()).hexdigest()
    cached = args.cache / f"{digest}.json"
    if cached.exists():
        return json.loads(cached.read_text(encoding="utf-8"))
    if args.mock:
        return mock(messages)
    if args.cached_only:
        raise Refused("not cached")
    request = urllib.request.Request(
        args.base_url.rstrip("/") + "/chat/completions", data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {key}"})
    for attempt in range(10):
        try:
            with urllib.request.urlopen(request, timeout=300) as response:
                content = json.loads(response.read())["choices"][0]["message"]["content"]
            reply = json.loads(content)
            cached.write_text(json.dumps(reply, ensure_ascii=False), encoding="utf-8")
            return reply
        except urllib.error.HTTPError as error:
            if error.code in (400, 401, 402, 403):
                raise Refused(f"HTTP {error.code} {error.read()[:300]!r}")
            reason = f"HTTP {error.code}"
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, KeyError) as error:
            reason = repr(error)
        wait = min(60, 2 ** attempt) + random.random()
        print(f"  retry in {wait:.0f}s: {reason}", file=sys.stderr)
        time.sleep(wait)
    raise RuntimeError("DeepSeek kept failing; rerun later, finished batches are cached")


def run(batches, work, label):
    results, done = [], 0
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        for result in pool.map(work, batches):
            results.append(result)
            done += 1
            if done % 10 == 0 or done == len(batches):
                print(f"{label}: {done}/{len(batches)}", file=sys.stderr)
    return results


def chunks(items, size):
    return [items[i:i + size] for i in range(0, len(items), size)]

# --- propose ----------------------------------------------------------------

PROPOSE = """你在为中文输入法的表情候选整理关键词。对每个表情，给出最多 6 个中国大陆用户在聊天中\
真的会打、并且希望看到这个表情的简体中文词：常用口语、网络用语、单字均可（如 烟→🚬，哭→😭，\
破防→😭，冲→💪，好吃→😋）。不要重复已有关键词，不要生僻书面语、人名、品牌、地名，\
不要带歧视或冒犯的用法。没有合适的词就给空列表。\
只输出 JSON：{"items":[{"emoji":"…","words":["…"]}]}"""


def propose(batch):
    try:
        return propose_batch(batch)
    except Refused as error:
        refused[:1] = [str(error)]
        return []


def propose_batch(batch):
    payload = {"emoji": [{"emoji": e, "name": names[e], "known": sorted(cldr.get(e, []))[:12]} for e in batch]}
    reply = ask(PROPOSE, payload)
    pairs = []
    for item in reply.get("items", []):
        emoji = item.get("emoji")
        if emoji not in batch:
            continue
        for word in item.get("words", [])[:6]:
            word = str(word).strip()
            if 1 <= len(word) <= 6 and re.fullmatch(r"[㐀-鿿]+", word):
                pairs.append((word, emoji))
    return pairs


proposed = {pair for result in run(chunks(emoji_list, args.propose_batch), propose, "propose") for pair in result}

# --- review -----------------------------------------------------------------

REVIEW = """你在审核中文输入法的表情候选：用户打出 word 时，候选里出现 emoji。给每一对打分：\
3 = 打这个词的人最想要的就是它（开心→😄，烟→🚬）；2 = 很贴切；1 = 勉强相关；\
0 = 不相关、误导、或不宜给出（冒犯、歧视、宗教政治敏感）。只看这一对本身。\
只输出 JSON：{"scores":[{"i":0,"score":3}]}"""

# Pairs the output already scores keep their score; only the rest are asked.
known = {}
if args.output.exists():
    for line in args.output.read_text(encoding="utf-8").splitlines():
        fields = line.split("\t")
        if not line.startswith("#") and len(fields) == 4 and fields[2].isdigit():
            known[(fields[0], fields[1])] = (int(fields[2]), fields[3])
subset = set(emoji_list)
pairs = sorted(({p for p in shipped if p[1] in subset} | proposed) - set(known))
random.Random(7).shuffle(pairs)


def review(batch):
    try:
        return review_batch(batch)
    except Refused as error:
        refused[:1] = [str(error)]
        return {}


def review_batch(batch):
    payload = {"pairs": [{"i": i, "word": w, "emoji": e, "name": names[e]} for i, (w, e) in enumerate(batch)]}
    scores = {}
    for item in ask(REVIEW, payload).get("scores", []):
        if isinstance(item.get("i"), int) and 0 <= item["i"] < len(batch) and item.get("score") in (0, 1, 2, 3):
            scores[batch[item["i"]]] = item["score"]
    return scores


scores = {}
for result in run(chunks(pairs, args.review_batch), review, "review"):
    scores.update(result)

# --- output -----------------------------------------------------------------

source = {p: "cldr" for p in shipped}
merged = {p: (score, source.get(p, "llm")) for p, score in scores.items()}
merged.update(known)
lines = [f"{w}\t{e}\t{merged[(w, e)][0]}\t{merged[(w, e)][1]}" for w, e in sorted(merged)]
model = "mock" if args.mock else args.model
args.output.write_text(f"# word\temoji\tscore 0-3\tsource. {model} via Scripts/annotate_chinese_emoji.py\n"
                       + "\n".join(lines) + "\n", encoding="utf-8")
missing = len(pairs) - len(scores)
print(f"{args.output}: {len(lines)} pairs ({len(proposed)} proposed){f', {missing} unscored' if missing else ''}")
if refused:
    sys.exit(f"DeepSeek refused the request ({refused[0]}); rerun once that is fixed, finished batches are cached")

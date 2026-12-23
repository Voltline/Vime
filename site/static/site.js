// Remembers the language picked in the menu and closes the menu on outside clicks.
document.addEventListener("click", function (event) {
  var link = event.target.closest("[data-lang]");
  if (link) {
    try { localStorage.setItem("vime.lang", link.getAttribute("data-lang")); } catch (error) {}
  }
  document.querySelectorAll("details.language[open]").forEach(function (menu) {
    if (!menu.contains(event.target)) menu.removeAttribute("open");
  });
});

document.addEventListener("keydown", function (event) {
  if (event.key !== "Escape") return;
  document.querySelectorAll("details.language[open]").forEach(function (menu) {
    menu.removeAttribute("open");
    menu.querySelector("summary").focus();
  });
});

// The home page story. Pins the scenes when motion is allowed and the
// screen is tall enough and sets --p, each scene's scroll progress from 0 to 1; the page
// reads in full without it.
(function () {
  var story = document.querySelector(".story");
  if (!story) return;
  var root = document.documentElement;
  var wide = window.matchMedia("(min-height: 500px) and (prefers-reduced-motion: no-preference)");
  var scenes = story.querySelectorAll("[data-scene]");
  var cands = story.querySelector(".cands");
  var keys = story.querySelector(".typed-keys");
  var demo = JSON.parse(cands.getAttribute("data-demo"));
  var mark = cands.querySelector(".mark");
  var tiles = story.querySelector(".tiles");
  var shown = -1, pending = false;

  function clamp(value) { return Math.min(1, Math.max(0, value)); }

  function type(p) {
    var count = demo.keys.length;
    var step = Math.min(count - 1, Math.floor(p / 0.8 * count));
    var done = p > 0.86;
    var state = done ? count : step;
    if (state === shown) return;
    shown = state;
    var words = done || step >= demo.steps.length ? demo.final : demo.steps[step];
    keys.textContent = demo.keys[Math.min(step, count - 1)];
    cands.textContent = "";
    words.forEach(function (word, index) {
      var span = document.createElement("span");
      span.textContent = word;
      if (index === 0 && done && mark) span.appendChild(mark);
      cands.appendChild(span);
    });
    cands.classList.toggle("done", done);
  }

  function update() {
    pending = false;
    if (!root.classList.contains("story-on")) return;
    var height = window.innerHeight;
    var header = document.querySelector(".site-header");
    // Every measurement first, then every write: a read after a write
    // forces a fresh layout, once per scene on every scrolled frame.
    var headHeight = header ? header.offsetHeight : 0;
    var boxes = Array.prototype.map.call(scenes, function (scene) { return scene.getBoundingClientRect(); });
    var skins = story.querySelector("[data-scene='skins']");
    var travel = skins ? Math.max(0, skins.querySelector(".skins").scrollWidth - skins.clientWidth) : 0;
    var tilesTop = tiles.getBoundingClientRect().top;
    if (header) root.style.setProperty("--head", headHeight + "px");
    scenes.forEach(function (scene, index) {
      var box = boxes[index];
      var p = clamp(-box.top / Math.max(1, box.height - height));
      scene.style.setProperty("--p", p.toFixed(4));
      switch (scene.getAttribute("data-scene")) {
        case "hero":
          root.style.setProperty("--brand", clamp(p * 3 - 1).toFixed(2));
          break;
        case "langs":
          scene.setAttribute("data-active", Math.min(3, Math.floor(p * 4)));
          break;
        case "type":
          type(p);
          break;
        case "zero":
          scene.classList.toggle("dark", p > 0.25);
          break;
        case "skins":
          scene.style.setProperty("--x", (-p * travel).toFixed(1) + "px");
          break;
      }
    });
    if (tilesTop < height * 0.85) tiles.classList.add("in");
  }

  function schedule() {
    if (!pending) { pending = true; window.requestAnimationFrame(update); }
  }

  function apply() {
    root.classList.toggle("story-on", wide.matches);
    if (!wide.matches) {
      // Back to the plain page: the finished sentence and every tile.
      shown = -1;
      type(1);
      scenes[1].setAttribute("data-active", "0");
      root.style.removeProperty("--brand");
    }
    update();
  }

  window.addEventListener("scroll", schedule, { passive: true });
  window.addEventListener("resize", schedule);
  if (wide.addEventListener) wide.addEventListener("change", apply); else wide.addListener(apply);
  apply();
})();

// The engine page. The opening follows one input in four steps: scrolling
// moves through them where the stage can be pinned, the buttons always do.
// The architecture drawing shows one layer's text at a time.
(function () {
  var page = document.querySelector(".eng");
  if (!page) return;
  var root = document.documentElement;
  var calm = window.matchMedia("(prefers-reduced-motion: reduce)");
  var track = page.querySelector(".eng-track");
  var stage = page.querySelector(".eng-stage");
  var demo = JSON.parse(stage.getAttribute("data-demo"));
  var steps = stage.querySelectorAll(".eng-steps li");
  var clock = stage.querySelectorAll(".clock button");
  var swaps = stage.querySelectorAll(".swap button");
  var words = stage.querySelectorAll(".words li");
  var before = stage.querySelector(".before");
  var typed = stage.querySelector(".field u");
  var gloss = stage.querySelector(".eng-scene .gloss");
  var spoken = stage.querySelector(".spoken");
  var step = -1, context = 0, chosen = false, pending = false, width = 0, height = 0;

  function draw(nextStep, nextContext) {
    if (nextStep === step && nextContext === context) return;
    step = nextStep;
    context = nextContext;
    var order = step === 3 ? demo.orders[2] : step === 2 ? demo.orders[1][context] : demo.orders[0];
    var bars = demo.bars[Math.max(0, step - 1)];
    stage.setAttribute("data-step", step);
    steps.forEach(function (item, index) { item.classList.toggle("on", index === step); });
    clock.forEach(function (button, index) {
      button.classList.toggle("on", index <= step);
      if (index === step) button.setAttribute("aria-current", "step"); else button.removeAttribute("aria-current");
    });
    swaps.forEach(function (button, index) { button.setAttribute("aria-pressed", String(index === context)); });
    words.forEach(function (item) {
      var place = order.indexOf(item.getAttribute("data-word"));
      item.classList.toggle("shown", place >= 0);
      item.classList.toggle("first", place === 0);
      item.style.setProperty("--i", place < 0 ? 3 : place);
      item.style.setProperty("--w", place < 0 ? 0 : bars[place]);
    });
    before.textContent = step === 3 ? demo.blank : demo.contexts[context];
    before.classList.toggle("blank", step === 3);
    typed.textContent = step === 0 ? demo.typing : step === 1 ? demo.typed : order[0];
    gloss.textContent = step === 3 ? "" : demo.gloss[context];
    spoken.textContent = step === 0 ? "" : order.join(", ");
  }

  function sync() {
    pending = false;
    var header = document.querySelector(".site-header");
    if (header) root.style.setProperty("--head", header.offsetHeight + "px");
    if (!page.classList.contains("pinned")) return;
    var box = track.getBoundingClientRect();
    var p = Math.min(0.999, Math.max(0, -box.top / Math.max(1, box.height - stage.offsetHeight))) * 4;
    // The model step turns to the second sentence by itself until the visitor picks one.
    draw(Math.floor(p), chosen ? context : p >= 2.55 && p < 3 ? 1 : 0);
  }

  function schedule() {
    if (!pending) { pending = true; window.requestAnimationFrame(sync); }
  }

  // Pins the stage only where all of it fits under the header.
  function apply() {
    width = window.innerWidth;
    height = window.innerHeight;
    var end = track.getBoundingClientRect().bottom;
    page.classList.remove("pinned");
    var header = document.querySelector(".site-header");
    page.classList.toggle("pinned", !calm.matches && (header ? header.offsetHeight : 0) + stage.offsetHeight + 12 <= height);
    // Pinning changes the track's length: a reader already past it stays put.
    if (end < 0) window.scrollBy({ top: track.getBoundingClientRect().bottom - end, behavior: "instant" });
    if (step < 0) draw(0, 0);
    sync();
  }

  // A phone's address bar changes the height while scrolling; that alone
  // must not turn the page's length around.
  function resized() {
    if (window.innerWidth !== width || Math.abs(window.innerHeight - height) > 120) apply(); else schedule();
  }

  stage.querySelectorAll("[hidden]").forEach(function (part) { part.hidden = false; });
  stage.classList.toggle("has-gloss", demo.gloss.some(Boolean));
  page.classList.add("live");
  swaps.forEach(function (button, index) {
    button.addEventListener("click", function () { chosen = true; draw(step, index); });
  });
  clock.forEach(function (button, index) {
    button.addEventListener("click", function () {
      if (!page.classList.contains("pinned")) { draw(index, context); return; }
      var box = track.getBoundingClientRect();
      window.scrollTo({ top: window.scrollY + box.top + (box.height - stage.offsetHeight) * (index + 0.25) / 4, behavior: "smooth" });
    });
  });
  window.addEventListener("scroll", schedule, { passive: true });
  window.addEventListener("resize", resized);
  if (calm.addEventListener) calm.addEventListener("change", apply); else calm.addListener(apply);
  // Measured too early, the stage can look too tall to pin: measure again
  // once styles and fonts are in.
  if (document.readyState !== "complete") window.addEventListener("load", apply);
  if (document.fonts && document.fonts.ready) document.fonts.ready.then(apply);
  apply();

  var links = Array.prototype.slice.call(page.querySelectorAll(".iso a"));
  var slabs = page.querySelectorAll(".slab");
  var sheets = page.querySelectorAll(".sheets article");
  function layer(current) {
    function place(element, index) {
      element.style.setProperty("--shift", index === current ? "0px" : "calc(var(--s) * " + (index < current ? -0.32 : 0.085) + ")");
    }
    links.forEach(function (link, index) {
      place(link.parentNode, index);
      if (index === current) link.setAttribute("aria-current", "true"); else link.removeAttribute("aria-current");
    });
    slabs.forEach(function (slab) {
      var index = Number(slab.getAttribute("data-layer"));
      place(slab, index);
      slab.classList.toggle("on", index === current);
    });
    sheets.forEach(function (sheet, index) { sheet.classList.toggle("on", index === current); });
  }
  page.querySelector(".iso").addEventListener("click", function (event) {
    var target = event.target.closest("[data-layer]");
    if (!target) return;
    event.preventDefault();
    layer(Number(target.getAttribute("data-layer")));
  });
  links.forEach(function (link, index) {
    link.addEventListener("keydown", function (event) {
      var move = event.key === "ArrowDown" ? 1 : event.key === "ArrowUp" ? -1 : 0;
      var next = links[index + move];
      if (!move || !next) return;
      event.preventDefault();
      next.focus();
      layer(index + move);
    });
  });
  layer(3);
})();

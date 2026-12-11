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

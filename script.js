/* Keyfreq heat-map renderer.
 *
 * The report is a self-contained HTML file: one <section data-mode="...">
 * per major mode, each holding a <canvas> and a <table>.  Shortcuts are
 * stored as <code data-count="N">C-n, &lt;down&gt;</code>, so the renderer
 * never has to build a CSS selector out of a mode name (mode names may
 * contain "/" or other characters that are not valid in a selector).
 */
(function () {
    "use strict";

    /* Apple keyboard layout, in key units.  Kept as a single constant so
       it is not rebuilt for every canvas. */
    /* What the key cap actually prints.  The names in LAYOUT stay the ones
       the data is keyed on; these are only what gets drawn. */
    var KEY_LABEL = {
        "ESC": "esc",
        "TAB": "\u21e5",
        "CAPSLOCK": "\u21ea",
        "backspace": "\u232b",
        "RET": "\u21a9",
        "S": "\u21e7",
        "RSHIFT": "\u21e7",
        "SPC": "space",
        "C": "\u2303",
        "M": "\u2325",
        "CMD": "\u2318",
        "R_CMD": "\u2318",
        "R_OPT": "\u2325",
        "G": "fn",
        "left": "\u2190",
        "up": "\u2191",
        "down": "\u2193",
        "right": "\u2192",
        "\u23cf": "\u23fb"
    };

    var LAYOUT = [
        // Top row
        {name: ['ESC'], x: 0, y: 0, width: 1.04, height: 0.75},
        {name: ['F1'], x: 1.04, y: 0, width: 1.0357, height: 0.75},
        {name: ['F2'], x: 2.08, y: 0, width: 1.0357, height: 0.75},
        {name: ['F3'], x: 3.12, y: 0, width: 1.0357, height: 0.75},
        {name: ['F4'], x: 4.16, y: 0, width: 1.0357, height: 0.75},
        {name: ['F5'], x: 5.20, y: 0, width: 1.0357, height: 0.75},
        {name: ['F6'], x: 6.24, y: 0, width: 1.0357, height: 0.75},
        {name: ['F7'], x: 7.28, y: 0, width: 1.0357, height: 0.75},
        {name: ['F8'], x: 8.32, y: 0, width: 1.0357, height: 0.75},
        {name: ['F9'], x: 9.36, y: 0, width: 1.0357, height: 0.75},
        {name: ['F10'], x: 10.40, y: 0, width: 1.0357, height: 0.75},
        {name: ['F11'], x: 11.44, y: 0, width: 1.0357, height: 0.75},
        {name: ['F12'], x: 12.48, y: 0, width: 1.0357, height: 0.75},
        {name: ['⏏'], x: 13.52, y: 0, width: 1, height: 0.75},
        // First row
        {name: ['~', '`'], x: 0, y: 1.25, width: 1, height: 1},
        {name: ['!', '1'], x: 1, y: 1.25, width: 1, height: 1},
        {name: ['@', '2'], x: 2, y: 1.25, width: 1, height: 1},
        {name: ['#', '3'], x: 3, y: 1.25, width: 1, height: 1},
        {name: ['$', '4'], x: 4, y: 1.25, width: 1, height: 1},
        {name: ['%', '5'], x: 5, y: 1.25, width: 1, height: 1},
        {name: ['^', '6'], x: 6, y: 1.25, width: 1, height: 1},
        {name: ['&', '7'], x: 7, y: 1.25, width: 1, height: 1},
        {name: ['*', '8'], x: 8, y: 1.25, width: 1, height: 1},
        {name: ['(', '9'], x: 9, y: 1.25, width: 1, height: 1},
        {name: [')', '0'], x: 10, y: 1.25, width: 1, height: 1},
        {name: ['_', '-'], x: 11, y: 1.25, width: 1, height: 1},
        {name: ['+', '='], x: 12, y: 1.25, width: 1, height: 1},
        {name: ['backspace'], x: 13, y: 1.25, width: 1.5, height: 1},
        // Second row
        {name: ['TAB'], x: 0, y: 2.25, width: 1.5, height: 1},
        {name: ['q'], x: 1.5, y: 2.25, width: 1, height: 1},
        {name: ['w'], x: 2.5, y: 2.25, width: 1, height: 1},
        {name: ['e'], x: 3.5, y: 2.25, width: 1, height: 1},
        {name: ['r'], x: 4.5, y: 2.25, width: 1, height: 1},
        {name: ['t'], x: 5.5, y: 2.25, width: 1, height: 1},
        {name: ['y'], x: 6.5, y: 2.25, width: 1, height: 1},
        {name: ['u'], x: 7.5, y: 2.25, width: 1, height: 1},
        {name: ['i'], x: 8.5, y: 2.25, width: 1, height: 1},
        {name: ['o'], x: 9.5, y: 2.25, width: 1, height: 1},
        {name: ['p'], x: 10.5, y: 2.25, width: 1, height: 1},
        {name: ['{', '['], x: 11.5, y: 2.25, width: 1, height: 1},
        {name: ['}', ']'], x: 12.5, y: 2.25, width: 1, height: 1},
        {name: ['|', '\\'], x: 13.5, y: 2.25, width: 1, height: 1},
        // Third row
        {name: ['CAPSLOCK'], x: 0, y: 3.25, width: 1.75, height: 1},
        {name: ['a'], x: 1.75, y: 3.25, width: 1, height: 1},
        {name: ['s'], x: 2.75, y: 3.25, width: 1, height: 1},
        {name: ['d'], x: 3.75, y: 3.25, width: 1, height: 1},
        {name: ['f'], x: 4.75, y: 3.25, width: 1, height: 1},
        {name: ['g'], x: 5.75, y: 3.25, width: 1, height: 1},
        {name: ['h'], x: 6.75, y: 3.25, width: 1, height: 1},
        {name: ['j'], x: 7.75, y: 3.25, width: 1, height: 1},
        {name: ['k'], x: 8.75, y: 3.25, width: 1, height: 1},
        {name: ['l'], x: 9.75, y: 3.25, width: 1, height: 1},
        {name: [':', ';'], x: 10.75, y: 3.25, width: 1, height: 1},
        {name: ['"', "'"], x: 11.75, y: 3.25, width: 1, height: 1},
        {name: ['RET'], x: 12.75, y: 3.25, width: 1.75, height: 1},
        // Fourth row
        {name: ['S'], x: 0, y: 4.25, width: 2.25, height: 1},
        {name: ['z'], x: 2.25, y: 4.25, width: 1, height: 1},
        {name: ['x'], x: 3.25, y: 4.25, width: 1, height: 1},
        {name: ['c'], x: 4.25, y: 4.25, width: 1, height: 1},
        {name: ['v'], x: 5.25, y: 4.25, width: 1, height: 1},
        {name: ['b'], x: 6.25, y: 4.25, width: 1, height: 1},
        {name: ['n'], x: 7.25, y: 4.25, width: 1, height: 1},
        {name: ['m'], x: 8.25, y: 4.25, width: 1, height: 1},
        {name: ['<', ','], x: 9.25, y: 4.25, width: 1, height: 1},
        {name: ['>', '.'], x: 10.25, y: 4.25, width: 1, height: 1},
        {name: ['?', '/'], x: 11.25, y: 4.25, width: 1, height: 1},
        {name: ['RSHIFT'], x: 12.25, y: 4.25, width: 2.25, height: 1},
        // Fifth row
        {name: ['G'], x: 0, y: 5.25, width: 1, height: 1},
        {name: ['C'], x: 1, y: 5.25, width: 1, height: 1},
        {name: ['M'], x: 2, y: 5.25, width: 1, height: 1},
        {name: ['CMD'], x: 3, y: 5.25, width: 1.25, height: 1},
        {name: ['SPC'], x: 4.25, y: 5.25, width: 5, height: 1},
        {name: ['R_CMD'], x: 9.25, y: 5.25, width: 1.25, height: 1},
        {name: ['R_OPT'], x: 10.5, y: 5.25, width: 1, height: 1},
        {name: ['left'], x: 11.5, y: 5.75, width: 1, height: 0.5},
        {name: ['up'], x: 12.5, y: 5.25, width: 1, height: 0.5},
        {name: ['down'], x: 12.5, y: 5.75, width: 1, height: 0.5},
        {name: ['right'], x: 13.5, y: 5.75, width: 1, height: 0.5}
    ];

    var LEGEND_W = 2.5;                 // keys of horizontal room for the scale
    var MODIFIERS = ["C", "S", "M", "G", "s"];

    /* "C-x C-s", "<menu-bar> <file>" and the like. */
    function splitShortcut(text) {
        return String(text || "")
            .split(",")
            .map(function (s) { return s.trim(); })
            .filter(function (s) { return s.length > 0; });
    }

    /* menu-bar / tool-bar / mouse paths are not keystrokes. */
    var PSEUDO = /<[^>]*(menu-bar|tool-bar|tab-bar|mode-line|scroll-bar|divider|vertical-line)/i;

    function isPseudo(binding) {
        return PSEUDO.test(binding) || /mouse|wheel/i.test(binding);
    }

    /* keyfreq counts commands, not keys.  A command usually has several
       bindings (next-line is both C-n and <down>), so crediting every one
       of them would multiply the counts.  Only the first binding that is
       a real keystroke is taken as the representative one. */
    function firstBinding(text) {
        var parts = String(text || "").split(",");
        for (var i = 0; i < parts.length; i++) {
            var part = parts[i].trim();
            if (part && !isPseudo(part)) return part;
        }
        return null;
    }

    /* Emacs key descriptions put the modifiers first: C- M- S- s- H- A-.
       `s-' is Super -- the macOS Command key -- so the leading letter must
       not be mistaken for the letter key of the same name. */
    var MODIFIER_KEYCAP = {
        "C": "C",       /* Control */
        "M": "M",       /* Meta, the Option key */
        "S": "S",       /* Shift */
        "s": "CMD",     /* Super, the Command key */
        "A": "M",       /* Alt is the same physical key as Meta here */
        "H": null       /* Hyper has no key of its own */
    };

    /* "<return>" and friends mean a keycap that is not spelled that way. */
    var NAMED_KEYCAP = {
        "return": "RET", "ret": "RET", "newline": "RET", "linefeed": "RET",
        "space": "SPC", "tab": "TAB", "backtab": "TAB",
        "backspace": "backspace", "delete": "backspace",
        "deletechar": "backspace", "escape": "ESC", "esc": "ESC",
        "prior": null, "next": null, "home": null, "end": null
    };

    function parseChord(chord) {
        var modifiers = [];
        var rest = chord;
        var match = /^([CMSsHA])-/.exec(rest);
        while (match) {
            if (MODIFIER_KEYCAP[match[1]]) modifiers.push(MODIFIER_KEYCAP[match[1]]);
            rest = rest.slice(2);
            match = /^([CMSsHA])-/.exec(rest);
        }
        return { modifiers: modifiers, base: rest };
    }

    function keycapFor(base) {
        /* a modifier may prefix a named key, as in C-<left> */
        base = base.replace(/^</, "").replace(/>$/, "");
        var lower = base.toLowerCase();
        if (Object.prototype.hasOwnProperty.call(NAMED_KEYCAP, lower)) {
            return NAMED_KEYCAP[lower];
        }
        if (/^f([1-9]|1[0-2])$/.test(lower)) return "F" + lower.slice(1);
        return base;
    }

    /* "C-x C-s" -> ["C","x","C","s"];  "s-q" -> ["CMD","q"]. */
    function shortcutKeys(binding) {
        if (/mouse/i.test(binding)) return [];
        var out = [];
        String(binding).split(/\s+/).forEach(function (chord) {
            chord = chord.replace(/^</, "").replace(/>$/, "");
            if (!chord) return;
            var parsed = parseChord(chord);
            parsed.modifiers.forEach(function (name) { out.push(name); });
            var base = keycapFor(parsed.base);
            if (!base) return;
            /* an uppercase letter is shift plus that letter */
            if (/^[A-Z]$/.test(base)) {
                out.push("S");
                base = base.toLowerCase();
            }
            out.push(base);
        });
        return out;
    }

    function mapsToKey(name) {
        for (var i = 0; i < LAYOUT.length; i++) {
            if (LAYOUT[i].name.indexOf(name) >= 0) return true;
        }
        return false;
    }

    /* ---------- geometry and colour ---------- */

    var U = 34;                 /* one key unit, CSS px */
    var GAP = 2;                /* gap between key caps */
    var RADIUS = 6;

    function roundRect(ctx, x, y, w, h, r) {
        var radius = Math.min(r, w / 2, h / 2);
        ctx.beginPath();
        ctx.moveTo(x + radius, y);
        ctx.arcTo(x + w, y, x + w, y + h, radius);
        ctx.arcTo(x + w, y + h, x, y + h, radius);
        ctx.arcTo(x, y + h, x, y, radius);
        ctx.arcTo(x, y, x + w, y, radius);
        ctx.closePath();
    }

    /* One accent ramp instead of a rainbow: a neutral key cap reddens as it
       gets hotter.  A rainbow (jet) ramp invents boundaries that are not in
       the data; this reads the way a heat map should. */
    function heatRGB(t) {
        t = Math.max(0, Math.min(1, t));
        return [Math.round(236 + (203 - 236) * t),
                Math.round(236 + (0 - 236) * t),
                Math.round(239 + (0 - 239) * t)];
    }

    function applyScale(value, max, mode) {
        if (!max) return 0;
        if (mode === "log") return Math.log1p(value) / Math.log1p(max);
        if (mode === "sqrt") return Math.sqrt(value / max);
        return value / max;
    }

    /* ---------- data ---------- */

    function readTable(section) {
        var cells = section.querySelectorAll("td[data-count]");
        var items = [];
        for (var i = 0; i < cells.length; i++) {
            items.push({
                count: parseInt(cells[i].getAttribute("data-count"), 10) || 0,
                text: cells[i].textContent
            });
        }
        return items;
    }

    /* ---------- drawing ---------- */

    var keyBoxes = [];          /* hit-test rectangles of the last draw */

    var FAMILY = "-apple-system, BlinkMacSystemFont, Arial, sans-serif";

    function fitFont(ctx, text, maxWidth, size) {
        var px = size;
        while (px > 6) {
            ctx.font = px + "px " + FAMILY;
            if (ctx.measureText(text).width <= maxWidth) break;
            px -= 1;
        }
        return px;
    }

    /* A key with two legends (":" over ";") prints both, like the key cap
       does: the shifted symbol small in the upper left, the base symbol
       below it.  Everything else gets its printed name, centred. */
    function drawKeyLabel(ctx, key, x, y, w, h, unit) {
        var pad = Math.max(2, unit * 0.09);
        var room = w - pad * 2;
        if (key.name.length > 1) {
            ctx.textAlign = "left";
            ctx.textBaseline = "top";
            fitFont(ctx, key.name[0], room, Math.round(unit * 0.29));
            ctx.fillText(key.name[0], x + pad, y + pad);
            ctx.textBaseline = "bottom";
            fitFont(ctx, key.name[1], room, Math.round(unit * 0.40));
            ctx.fillText(key.name[1], x + pad, y + h - pad);
        } else {
            var name = key.name[0];
            var text = KEY_LABEL[name] ||
                (/^[a-z]$/.test(name) ? name.toUpperCase() : name);
            ctx.textAlign = "center";
            ctx.textBaseline = "middle";
            fitFont(ctx, text, room, Math.round(unit * 0.30));
            ctx.fillText(text, x + w / 2, y + h / 2 + 1);
        }
        ctx.textAlign = "start";
        ctx.textBaseline = "alphabetic";
    }

    function draw(canvas, bag, scaleMode, focus, focusNames, related) {
        var dpr = window.devicePixelRatio || 1;
        var maxX = 0, maxY = 0;
        LAYOUT.forEach(function (k) {
            maxX = Math.max(maxX, k.x + k.width);
            maxY = Math.max(maxY, k.y + k.height);
        });

        var max = 0, total = 0, topName = null, topValue = 0;
        var focusValue = 0;
        if (focus && focusNames) {
            focusNames.forEach(function (name) {
                focusValue += bag[name] || 0;
            });
        }
        Object.keys(bag).forEach(function (name) {
            max = Math.max(max, bag[name]);
            total += bag[name];
            if (bag[name] > topValue) {
                topValue = bag[name];
                topName = name;
            }
        });

        /* fill the card instead of leaving the right half blank; the cap
           keeps the map from towering over the table on wide screens */
        var spanX = maxX + 0.8 + 3.4;
        var avail = canvas.parentNode ? canvas.parentNode.clientWidth : 0;
        if (avail > 0) {
            U = Math.max(18, Math.min(52, Math.floor(avail / spanX)));
        }

        var legendX = (maxX + 0.8) * U;

        var cssW = Math.round(legendX + U * 3.4);
        var cssH = Math.round((maxY + 0.6) * U);

        canvas.width = Math.round(cssW * dpr);
        canvas.height = Math.round(cssH * dpr);
        canvas.style.width = cssW + "px";
        canvas.style.height = cssH + "px";

        var ctx = canvas.getContext("2d");
        ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
        ctx.clearRect(0, 0, cssW, cssH);

        var dark = window.matchMedia &&
            window.matchMedia("(prefers-color-scheme: dark)").matches;
        var surface = dark ? "#26262a" : "#eceef1";
        var ink = dark ? "#e8e8ea" : "#1d1d1f";
        var muted = dark ? "#9a9aa0" : "#6b6b70";
        /* a key that is out of focus: shape only, no heat */
        var mutedSurface = dark ? "#1e1e21" : "#f4f4f6";
        var mutedEdge = dark ? "rgba(255,255,255,.05)" : "rgba(0,0,0,.05)";
        var mutedInk = dark ? "#55555b" : "#c2c2c8";
        var edge = dark ? "rgba(255,255,255,.10)" : "rgba(0,0,0,.10)";

        keyBoxes = [];
        ctx.textBaseline = "middle";
        ctx.font = (U * 0.26).toFixed(1) + "px -apple-system, Arial, sans-serif";

        LAYOUT.forEach(function (key) {
            var x = key.x * U + GAP / 2;
            var y = key.y * U + GAP / 2;
            var w = key.width * U - GAP;
            var h = key.height * U - GAP;
            var value = 0;
            key.name.forEach(function (n) { value += bag[n] || 0; });
            var t = applyScale(value, max, scaleMode);
            var rgb = heatRGB(t);
            var hot = t > 0.02;
            var isFocus = !!focus && key.name.indexOf(focus) >= 0;
            /* either legend of a two-symbol cap counts as related */
            var relatedHere = !!related && key.name.some(function (n) {
                return related[n];
            });
            /* a key that has nothing to do with the focused one keeps its
               shape but loses its heat, so the map stays readable */
            var muted = !!focus && !isFocus && !relatedHere;

            /* key cap: soft shadow, rounded, subtle border */
            ctx.save();
            if (!muted) {
                ctx.shadowColor = dark ? "rgba(0,0,0,.55)" : "rgba(0,0,0,.10)";
                ctx.shadowBlur = 3;
                ctx.shadowOffsetY = 1;
            }
            ctx.fillStyle = muted || !hot
                ? (muted ? mutedSurface : surface)
                : "rgb(" + rgb[0] + "," + rgb[1] + "," + rgb[2] + ")";
            roundRect(ctx, x, y, w, h, RADIUS);
            ctx.fill();
            ctx.restore();

            ctx.strokeStyle = isFocus ? "#cb0000"
                : (muted ? mutedEdge : (hot ? "rgba(0,0,0,.12)" : edge));
            ctx.lineWidth = isFocus ? 2 : 1;
            roundRect(ctx, x + 0.5, y + 0.5, w - 1, h - 1, RADIUS - 0.5);
            ctx.stroke();

            /* label: dark on light keys, white once the key is hot */
            ctx.fillStyle = muted ? mutedInk : (hot && t > 0.55 ? "#fff" : ink);
            drawKeyLabel(ctx, key, x, y, w, h, U);

            /* The count lives in the tooltip and the Top keys list, so the
               cap itself stays clean and the map is not colour-only. */

            keyBoxes.push({
                x: x, y: y, w: w, h: h,
                names: key.name,
                value: value,
                share: total ? value / total : 0
            });
        });

        canvas.setAttribute("aria-label",
            (topName
             ? "Keyboard heat map, " + total.toLocaleString() +
               " presses mapped; top key " + displayKeyName(topName) +
               " with " + topValue.toLocaleString()
             : "Keyboard heat map; no presses mapped"));

        /* legend: vertical ramp plus three labels */
        if (!max) return { max: 0, total: 0 };

        var barW = U * 0.55;
        var barTop = U * 0.7;
        var barBottom = maxY * U - U * 0.7;
        var barH = Math.max(U * 1.2, barBottom - barTop);
        var labelSize = Math.max(10, Math.round(U * 0.32));
        var legendTextX = legendX + barW + 8;
        var focusTop = U * 0.55;

        if (focus) {
            /* A clicked cap turns the legend into its own readout: the
               big number is that key, not the map-wide max.  Reserve the
               top of the column for it and shorten the ramp below. */
            barTop = Math.max(barTop,
                              focusTop + labelSize * 3 + labelSize * 1.3 + 16);
            barH = Math.max(U * 1.2, barBottom - barTop);
        }

        for (var i = 0; i < 120; i++) {
            var rgb2 = heatRGB(1 - i / 120);
            ctx.fillStyle = "rgb(" + rgb2[0] + "," + rgb2[1] + "," + rgb2[2] + ")";
            ctx.fillRect(legendX, barTop + (i * barH) / 120, barW, barH / 120 + 1);
        }
        ctx.strokeStyle = edge;
        ctx.lineWidth = 1;
        ctx.strokeRect(legendX + 0.5, barTop + 0.5, barW - 1, barH - 1);

        if (focus) {
            ctx.font = "600 " + Math.round(labelSize * 1.15) +
                "px -apple-system, Arial, sans-serif";
            ctx.fillStyle = ink;
            ctx.fillText(focusValue.toLocaleString(), legendTextX,
                         focusTop + labelSize);
            ctx.font = Math.round(labelSize * 0.85) +
                "px -apple-system, Arial, sans-serif";
            ctx.fillStyle = muted;
            ctx.fillText((focusNames || [focus]).join(" / "), legendTextX,
                         focusTop + labelSize * 2.1);
            ctx.fillText("presses", legendTextX,
                         focusTop + labelSize * 3);
        }

        /* the ramp keeps the map-wide scale; when one key is focused its
           endpoints are secondary so the key readout stays dominant */
        var rampSize = Math.round(labelSize * 0.8);
        ctx.font = rampSize + "px -apple-system, Arial, sans-serif";
        if (focus) {
            /* The ramp is only a relative colour scale here.  Printing the
               map-wide maximum under the focused key read like that key's
               own count, so keep the ramp unnumbered. */
            ctx.fillStyle = muted;
            ctx.fillText("relative scale", legendTextX, barTop);
            ctx.fillText("0", legendTextX, barTop + barH);
        } else {
            ctx.font = labelSize + "px -apple-system, Arial, sans-serif";
            ctx.fillStyle = ink;
            ctx.fillText(max.toLocaleString(), legendTextX, barTop);
            ctx.fillStyle = muted;
            ctx.fillText("0", legendTextX, barTop + barH);
            ctx.fillText(total.toLocaleString(), legendTextX,
                         barTop + labelSize + 10);
            ctx.fillText("presses", legendTextX,
                         barTop + labelSize * 2 + 12);
        }

        return { max: max, total: total };
    }

    /* ---------- data tables ---------- */

    var catalog = Object.create(null);   /* mode -> {command: shortcut text} */
    var counts = Object.create(null);    /* mode -> {command: count} */

    /* ---------- exclusions ----------
       Commands the reader ticked off in the report's Exclude panel.  They
       are dropped before any count reaches the heat map, the table or the
       counters above, so every view on the page agrees with the checklist.
       Nothing is written back to Emacs: it is a filter for this page only. */

    var excluded = Object.create(null);
    var excludedCount = 0;
    var excludeGeneration = 0;
    var visibleCache = { gen: -1, data: null };

    function isExcluded(command) {
        return excluded[command] === true;
    }

    /* `counts' without the ticked commands, rebuilt once per change. */
    function visibleCounts() {
        if (visibleCache.gen === excludeGeneration) return visibleCache.data;
        var out = Object.create(null);
        Object.keys(counts).forEach(function (mode) {
            var bag = counts[mode];
            if (!excludedCount) {
                out[mode] = bag;
                return;
            }
            var kept = Object.create(null);
            Object.keys(bag).forEach(function (command) {
                if (!isExcluded(command)) kept[command] = bag[command];
            });
            out[mode] = kept;
        });
        visibleCache = { gen: excludeGeneration, data: out };
        return out;
    }
    var history = null;

    function readTables() {
        var all = Array.prototype.slice.call(
            document.querySelectorAll("section[data-mode]"));
        all.forEach(function (section) {
            var id = section.getAttribute("data-mode");
            var bag = Object.create(null);
            var texts = Object.create(null);
            var rows = section.querySelectorAll("tbody tr");
            for (var i = 0; i < rows.length; i++) {
                var cells = rows[i].children;
                if (cells.length < 4) continue;
                var command = cells[2].textContent.trim();
                var countAttr = cells[3] && cells[3].getAttribute("data-count");
                bag[command] = countAttr !== null
                    ? (parseInt(countAttr, 10) || 0)
                    : (parseInt(cells[0].textContent.replace(/[^0-9]/g, ""), 10) || 0);
                var cell = cells[3];
                texts[command] = {
                    text: cell.textContent,
                    /* keys recorded at press time beat any later guess */
                    keys: parseKeyAttr(cell.getAttribute("data-keys"))
                };
            }
            counts[id] = bag;
            catalog[id] = texts;
        });
        return all;
    }

    /* ---------- the exclusion checklist ----------
       Built from the tables the report already carries, newest totals
       first, so the file does not repeat the command list a second time.
       The labels keep the all-time totals: they are the numbers the table
       showed before anything was ticked. */

    function commandTotals() {
        var totals = Object.create(null);
        Object.keys(counts).forEach(function (mode) {
            if (mode === "all") return;   /* the union repeats every mode */
            var bag = counts[mode];
            Object.keys(bag).forEach(function (command) {
                totals[command] = (totals[command] || 0) + bag[command];
            });
        });
        return totals;
    }

    function buildExcludeList(container) {
        var totals = commandTotals();
        var commands = Object.keys(totals).sort(function (a, b) {
            return (totals[b] - totals[a]) || a.localeCompare(b);
        });
        var fragment = document.createDocumentFragment();
        commands.forEach(function (command) {
            var item = document.createElement("label");
            item.className = "exclude-item";
            item.setAttribute("data-command", command.toLowerCase());
            var box = document.createElement("input");
            box.type = "checkbox";
            box.value = command;
            var name = document.createElement("span");
            name.className = "exclude-name";
            name.textContent = command;
            var total = document.createElement("span");
            total.className = "exclude-n";
            total.textContent = number(totals[command]);
            item.appendChild(box);
            item.appendChild(name);
            item.appendChild(total);
            fragment.appendChild(item);
        });
        container.appendChild(fragment);
        return commands.length;
    }

    function parseKeyAttr(value) {
        if (!value) return null;
        try {
            var parsed = JSON.parse(value);
            if (Array.isArray(parsed)) {
                var valid = parsed.filter(function (pair) {
                    return Array.isArray(pair) &&
                        typeof pair[0] === "string" &&
                        Number.isSafeInteger(pair[1]) &&
                        pair[1] > 0;
                });
                return valid.length ? valid : null;
            }
        } catch (e) {
            /* Older reports use the pipe-delimited representation below. */
        }

        /* Keep previously generated HTML reports readable. */
        var out = [];
        value.split("|").forEach(function (part) {
            var at = part.lastIndexOf(":");
            if (at <= 0) return;
            var count = parseInt(part.slice(at + 1), 10);
            if (!count) return;
            out.push([part.slice(0, at), count]);
        });
        return out.length ? out : null;
    }

    function bagFrom(pairs, resolve) {
        var bag = Object.create(null);
        for (var i = 0; i < pairs.length; i++) {
            var command = pairs[i][0];
            var n = pairs[i][1];
            var modeId = pairs[i][2];
            if (!n) continue;
            var info = resolve(command, modeId);
            if (!info) continue;

            if (info.keys) {
                /* The report carries the keys that were actually pressed.
                   They are all-time counts, so a period view uses their
                   proportions rather than their absolute values. */
                var total = 0;
                info.keys.forEach(function (pair) { total += pair[1]; });
                var scale = total ? n / total : 0;
                info.keys.forEach(function (pair) {
                    var keys = shortcutKeys(pair[0]);
                    var seen = Object.create(null);
                    keys.forEach(function (key) {
                        if (seen[key] || !mapsToKey(key)) return;
                        seen[key] = true;
                        /* Period views scale all-time key shares to the
                           period's command count.  Round each allocation:
                           a press count is an integer, and fractions made
                           the legend read "72,543.539 presses". */
                        bag[key] = (bag[key] || 0) + Math.round(pair[1] * scale);
                    });
                });
                continue;
            }

            var binding = firstBinding(info.text);
            if (!binding) continue;
            var keys = shortcutKeys(binding);
            var seen = Object.create(null);
            for (var k = 0; k < keys.length; k++) {
                var key = keys[k];
                if (seen[key] || !mapsToKey(key)) continue;
                seen[key] = true;
                bag[key] = (bag[key] || 0) + n;
            }
        }
        return bag;
    }

    function bagFor(modeId, period) {
        var store = periodKeyStore(period);
        var pairs;
        if (period === "now") {
            var c = visibleCounts()[modeId] || {};
            var t = catalog[modeId] || {};
            pairs = Object.keys(c).map(function (command) {
                return [command, c[command], modeId];
            });
            return bagFrom(pairs, function (command) { return t[command]; });
        }
        if (!history) return Object.create(null);
        var p = history.periodIndex[period];
        if (p === undefined) return Object.create(null);
        var rows = history.rows;
        var names = history.names;
        var out = [];
        for (var i = 0; i < rows.length; i++) {
            var row = rows[i];
            if (row[0] !== p) continue;
            var modeName = names[row[1]];
            if (modeId !== "all" && modeName !== modeId) continue;
            var command = names[row[2]];
            if (isExcluded(command)) continue;
            out.push([command, row[3], modeName]);
        }
        return bagFrom(out, function (command, m) {
            var entry = (catalog[m] || {})[command] ||
                (catalog.all || {})[command];
            /* this period's own keys beat the all-time ones */
            var keys = periodKeyPairs(store, m, command);
            if (!entry && !keys) return null;
            return {
                text: entry ? entry.text : "",
                keys: keys || (entry ? entry.keys : null)
            };
        });
    }

    function loadHistory() {
        var node = document.getElementById("keyfreq-data");
        if (!node) return null;
        try {
            var data = JSON.parse(node.textContent);
            var index = Object.create(null);
            data.periods.forEach(function (period, i) { index[period] = i; });
            data.periodIndex = index;
            return data;
        } catch (e) {
            return null;
        }
    }

    /* ---------- per-period recorded keys ----------
       keyRows is [period, mode, command, key, count]: the keys that were
       really pressed during that period.  Older reports (and days archived
       before the key archives existed) carry no keyRows, and the caller
       then falls back to the all-time split embedded in data-keys. */

    var periodKeyCache = Object.create(null);

    function buildPeriodKeys(periodIndex) {
        var out = Object.create(null);
        if (!history || !history.keyRows || !history.keyNames) return out;
        var rows = history.keyRows;
        var names = history.names;
        var keyNames = history.keyNames;
        for (var i = 0; i < rows.length; i++) {
            var row = rows[i];
            if (row.length < 5 || row[0] !== periodIndex) continue;
            var mode = names[row[1]];
            var command = names[row[2]];
            var key = keyNames[row[3]];
            if (!mode || !command || !key) continue;
            var byMode = out[mode] || (out[mode] = Object.create(null));
            (byMode[command] || (byMode[command] = [])).push([key, row[4]]);
        }
        return out;
    }

    /* mode -> command -> [[key, count]], or null for "now" (whose keys are
       already in the table) and for a period with no recorded keys. */
    function periodKeyStore(period) {
        if (period === "now" || !history) return null;
        var p = history.periodIndex[period];
        if (p === undefined) return null;
        if (periodKeyCache[p] === undefined) {
            periodKeyCache[p] = buildPeriodKeys(p);
        }
        return periodKeyCache[p];
    }

    function periodKeyPairs(store, modeId, command) {
        if (!store) return null;
        if (modeId !== "all") {
            var byMode = store[modeId];
            return (byMode && byMode[command]) || null;
        }
        /* "all" sums the same command across every mode */
        var acc = Object.create(null);
        var found = false;
        Object.keys(store).forEach(function (mode) {
            var list = store[mode][command];
            if (!list) return;
            found = true;
            list.forEach(function (pair) {
                acc[pair[0]] = (acc[pair[0]] || 0) + pair[1];
            });
        });
        if (!found) return null;
        return Object.keys(acc).map(function (key) {
            return [key, acc[key]];
        });
    }

    /* ---------- sorting ---------- */

    function escapeHTML(text) {
        return String(text)
            .replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;")
            .replace(/"/g, "&quot;");
    }

    function sortValue(row, key) {
        switch (key) {
        case "count":
            /* the count sits in the cell marked data-count; the character
               table keeps it in its first column, the mode tables in the
               fourth */
            var cell = row.querySelector("td[data-count]");
            return cell
                ? (parseInt(cell.getAttribute("data-count"), 10) || 0)
                : 0;
        case "percent":
            return parseFloat(row.children[1].textContent) || 0;
        case "shortcut":
            /* an unbound key is no binding, so it sorts to the bottom */
            var text = row.children[3].textContent.trim();
            return text.indexOf("unbound key") >= 0 ? "" : text;
        default:
            return row.children[2].textContent.trim();
        }
    }

    function compareValues(a, b) {
        if (typeof a === "number" && typeof b === "number") return a - b;
        return String(a).localeCompare(String(b), undefined,
                                       {numeric: true, sensitivity: "base"});
    }

    var sortState = { key: "count", dir: -1 };
    /* the character table has its own order: sorting it must not reshuffle
       the per-mode tables, and their Shortcut column does not exist here */
    var charSortState = { key: "count", dir: -1 };

    function sortRowsOf(table, key, direction, state) {
        var tbody = table.querySelector("tbody");
        if (!tbody) return;
        var rows = Array.prototype.slice.call(tbody.rows);
        rows.sort(function (a, b) {
            var x = sortValue(a, key);
            var y = sortValue(b, key);
            /* commands with no key binding stay at the bottom */
            if (key === "shortcut") {
                if (!x && y) return 1;
                if (x && !y) return -1;
            }
            return compareValues(x, y) * direction;
        });
        rows.forEach(function (row) { tbody.appendChild(row); });

        Array.prototype.forEach.call(table.querySelectorAll("th"),
                                     function (th) {
                                         th.removeAttribute("aria-sort");
                                     });
        var header = table.querySelector('button[data-sort="' + key + '"]');
        if (header) {
            header.parentNode.setAttribute(
                "aria-sort", direction > 0 ? "ascending" : "descending");
        }
        var store = state || sortState;
        store.key = key;
        store.dir = direction;
        table.dataset.sortKey = key;
        table.dataset.sortDir = String(direction);
    }

    function makeSortable(table, state, propagate) {
        state = state || sortState;
        if (propagate === undefined) propagate = true;
        var buttons = table.querySelectorAll("th button.sort");
        Array.prototype.forEach.call(buttons, function (button) {
            button.addEventListener("click", function () {
                var key = button.getAttribute("data-sort");
                var direction = -1;
                if (key === state.key) {
                    direction = -state.dir;
                } else if (key === "command" || key === "shortcut") {
                    direction = 1;      /* names read best A-to-Z */
                }
                sortRowsOf(table, key, direction, state);
                if (!propagate) return;
                /* the other mode tables inherit the choice, so switching
                   modes never silently changes the order */
                Array.prototype.forEach.call(
                    document.querySelectorAll("section[data-mode] table"),
                    function (other) {
                        if (other !== table) sortRowsOf(other, key, direction);
                    });
            });
        });
    }

    /* ---------- mode statistics ---------- */

    function periodModeCounts(period) {
        /* mode -> {command: presses}; "now" uses the tables read at boot */
        if (period === "now") return visibleCounts();
        var out = Object.create(null);
        if (!history) return out;
        var p = history.periodIndex[period];
        if (p === undefined) return out;
        var rows = history.rows;
        var names = history.names;
        for (var i = 0; i < rows.length; i++) {
            var row = rows[i];
            if (row[0] !== p) continue;
            var mode = names[row[1]];
            var command = names[row[2]];
            if (isExcluded(command)) continue;
            if (!out[mode]) out[mode] = Object.create(null);
            out[mode][command] = (out[mode][command] || 0) + row[3];
        }
        return out;
    }

    function realModes(data) {
        return Object.keys(data).filter(function (mode) { return mode !== "all"; });
    }

    function modeTotals(data) {
        var totals = Object.create(null);
        realModes(data).forEach(function (mode) {
            var sum = 0;
            var bag = data[mode];
            Object.keys(bag).forEach(function (command) { sum += bag[command]; });
            totals[mode] = sum;
        });
        return totals;
    }

    /* A key cap drawn as "F" is stored as "f"; a modifier cap is stored
       as "C" and prints as the control glyph. */
    function displayKeyName(name) {
        if (/^[a-z]$/.test(name)) return name.toUpperCase();
        return KEY_LABEL[name] || name;
    }

    function number(n) {
        return n.toLocaleString();
    }

    function refreshModeStats(data) {
        var totals = modeTotals(data);
        var grand = 0;
        realModes(data).forEach(function (mode) { grand += totals[mode]; });

        /* the Mode menu of the heat map card is the only mode picker */
        var select = document.getElementById("mode-select");
        if (select) {
            var selected = select.value;
            var options = Array.prototype.slice.call(select.options);
            var all = options.shift();          /* All major modes stays first */
            all.textContent = "All major modes (" + number(grand) + ")";
            options.forEach(function (option) {
                option.textContent = option.value + " (" +
                    number(totals[option.value] || 0) + ")";
            });
            options.sort(function (a, b) {
                return (totals[b.value] || 0) - (totals[a.value] || 0);
            });
            options.forEach(function (option) { select.appendChild(option); });
            select.insertBefore(all, select.firstChild);
            select.value = selected;
        }

    }

    var unionCache = { stamp: null, data: null };

    function unionOf(data) {
        if (unionCache.stamp === data) return unionCache.data;
        var union = Object.create(null);
        realModes(data).forEach(function (mode) {
            Object.keys(data[mode]).forEach(function (command) {
                union[command] = (union[command] || 0) + data[mode][command];
            });
        });
        unionCache = { stamp: data, data: union };
        return union;
    }

    function rebuildSection(section, data, period) {
        var table = section.querySelector("table");
        if (!table) return;
        var id = section.getAttribute("data-mode");
        var store = periodKeyStore(period);
        var bag = id === "all" ? unionOf(data) : (data[id] || {});
        var rows = Object.keys(bag).map(function (command) {
            return [command, bag[command]];
        });
        var sum = 0;
        rows.forEach(function (row) { sum += row[1]; });
        rows.sort(function (a, b) { return b[1] - a[1]; });

        var html = rows.map(function (row) {
            var command = row[0];
            var count = row[1];
            var percent = sum ? (count * 100 / sum) : 0;
            var entry = (catalog[id] || {})[command];
            if (entry === undefined) entry = (catalog.all || {})[command];
            var text = entry ? entry.text : "";
            /* the keys this period really used; the table drives the focus
               graph, so it has to agree with the canvas */
            var keys = periodKeyPairs(store, id, command) ||
                (entry ? entry.keys : null);
            var attr = keys ? " data-keys=\"" +
                escapeHTML(JSON.stringify(keys)) + "\"" : "";
            return "<tr><td>" + number(count) + "</td><td>" +
                percent.toFixed(2) + "%</td><td>" +
                escapeHTML(command) + "</td>" +
                "<td data-count=\"" + count + "\"" + attr + ">" +
                escapeHTML(text) + "</td></tr>";
        }).join("");

        table.querySelector("tbody").innerHTML = html ||
            "<tr><td colspan=\"4\" class=\"empty\">no presses in this period</td></tr>";
        sortRowsOf(table, sortState.key, sortState.dir);
    }

    /* ---------- typed characters ----------
       Every character a self-insert command produced, one row per distinct
       character, summed over the major modes.  The all-time table is written
       by Emacs for readers without JavaScript; this rebuilds it for the
       chosen period and for the commands ticked in the Exclude panel. */

    function selfInsertCommandP(command) {
        /* `self-insert-command' is remapped in many modes
           (org-self-insert-command and friends) */
        return command === "self-insert-command" ||
            (command.length > 20 &&
             command.slice(command.length - 20) === "-self-insert-command");
    }

    function characterKeyP(key) {
        if (typeof key !== "string" || !key.length) return false;
        if (key === "SPC") return true;      /* the space bar types a space */
        if (key.length === 1) return key.charCodeAt(0) >= 32;
        /* an emoji is one character, stored as a surrogate pair */
        return key.length === 2 &&
            key.charCodeAt(0) >= 0xD800 && key.charCodeAt(0) <= 0xDBFF;
    }

    function characterLabel(key) {
        return key === "SPC" ? "\u2423" : key;
    }

    function characterBag(period) {
        var out = Object.create(null);
        function add(command, key, count) {
            if (!selfInsertCommandP(command) || isExcluded(command)) return;
            if (!characterKeyP(key)) return;
            var label = characterLabel(key);
            out[label] = (out[label] || 0) + count;
        }
        if (period === "now") {
            realModes(catalog).forEach(function (mode) {
                var commands = catalog[mode];
                Object.keys(commands).forEach(function (command) {
                    var keys = commands[command].keys;
                    if (keys) {
                        keys.forEach(function (pair) {
                            add(command, pair[0], pair[1]);
                        });
                    }
                });
            });
            return out;
        }
        var store = periodKeyStore(period);
        Object.keys(store || {}).forEach(function (mode) {
            Object.keys(store[mode]).forEach(function (command) {
                store[mode][command].forEach(function (pair) {
                    add(command, pair[0], pair[1]);
                });
            });
        });
        return out;
    }

    var characterCache = { period: null, gen: -1, data: null };

    function characterData(period) {
        if (characterCache.period === period &&
            characterCache.gen === excludeGeneration) {
            return characterCache.data;
        }
        var bag = characterBag(period);
        var total = 0;
        var rows = Object.keys(bag).map(function (label) {
            total += bag[label];
            return { label: label, count: bag[label] };
        });
        characterCache = {
            period: period,
            gen: excludeGeneration,
            data: { total: total, rows: rows }
        };
        return characterCache.data;
    }

    var characterBuilt = { period: null, gen: -1 };

    function refreshCharTable(period) {
        var table = document.getElementById("char-table");
        if (!table) return;
        if (characterBuilt.period === period &&
            characterBuilt.gen === excludeGeneration) {
            return;
        }
        characterBuilt = { period: period, gen: excludeGeneration };
        var data = characterData(period);
        var html = data.rows.map(function (row) {
            var percent = data.total ? (row.count * 100 / data.total) : 0;
            return "<tr><td data-count=\"" + row.count + "\">" +
                number(row.count) + "</td><td>" + percent.toFixed(2) +
                "%</td><td>" + escapeHTML(row.label) + "</td></tr>";
        }).join("");
        table.querySelector("tbody").innerHTML = html ||
            "<tr><td colspan=\"3\" class=\"empty\">no characters typed " +
            (period === "now" ? "by a self-insert command" : "in this period") +
            "</td></tr>";
        table.dataset.period = period;
        table.dataset.total = String(data.total);
        sortRowsOf(table, charSortState.key, charSortState.dir, charSortState);
    }

    /* ---------- key focus ---------- */

    var focusKey = null;         /* primary name of the clicked cap, or null */
    var focusNames = null;       /* every name printed on that cap */
    var focusRelated = null;     /* {key: true} its neighbours */

    /* Every binding of a row, as lists of keycaps. */
    function rowKeyLists(cell) {
        var lists = [];
        var recorded = parseKeyAttr(cell.getAttribute("data-keys"));
        if (recorded) {
            recorded.forEach(function (pair) {
                var keys = shortcutKeys(pair[0]);
                if (keys.length) lists.push(keys);
            });
            return lists;
        }
        splitShortcut(cell.textContent).forEach(function (binding) {
            if (isPseudo(binding)) return;
            var keys = shortcutKeys(binding);
            if (keys.length) lists.push(keys);
        });
        return lists;
    }

    /* Two keys are related when they share a binding: a modifier with the
       key it modifies, or two keys of a multi-key sequence. */
    function buildKeyGraph(section) {
        var graph = Object.create(null);
        function link(a, b) {
            if (a === b) return;
            (graph[a] || (graph[a] = Object.create(null)))[b] = true;
            (graph[b] || (graph[b] = Object.create(null)))[a] = true;
        }
        var rows = section.querySelectorAll("tbody tr");
        for (var i = 0; i < rows.length; i++) {
            var cells = rows[i].children;
            if (cells.length < 4) continue;
            rowKeyLists(cells[3]).forEach(function (keys) {
                for (var a = 0; a < keys.length; a++) {
                    for (var b = a + 1; b < keys.length; b++) link(keys[a], keys[b]);
                }
            });
        }
        return graph;
    }

    function rowMatchesFocus(row) {
        if (!focusNames) return false;
        var cells = row.children;
        if (cells.length < 4) return false;
        return rowKeyLists(cells[3]).some(function (keys) {
            return keys.some(function (key) { return focusNames.indexOf(key) >= 0; });
        });
    }

    var filterInput = null;

    function filterQuery() {
        return filterInput ? filterInput.value.trim().toLowerCase() : "";
    }

    function rowMatchesFilter(row, query) {
        if (!query) return true;
        var cells = row.children;
        var command = cells[2] ? cells[2].textContent.toLowerCase() : "";
        var shortcut = cells[3] ? cells[3].textContent.toLowerCase() : "";
        return command.indexOf(query) >= 0 || shortcut.indexOf(query) >= 0;
    }

    function applyFocusToTable(section) {
        var rows = section.querySelectorAll("tbody tr");
        var query = filterQuery();
        var shown = 0;
        for (var i = 0; i < rows.length; i++) {
            var row = rows[i];
            row.hidden = (focusKey && !rowMatchesFocus(row)) ||
                !rowMatchesFilter(row, query);
            if (!row.hidden) shown += 1;
        }
        var status = document.getElementById("filter-status");
        if (status) {
            status.textContent = query
                ? (shown + " of " + rows.length + " commands")
                : "";
        }
    }

    /* ---------- wiring ---------- */

    function boot() {
        var canvas = document.getElementById("heatmap");
        var modeSelect = document.getElementById("mode-select");
        if (!canvas || !modeSelect) return;

        var scaleSelect = document.getElementById("scale-select");
        var periodSelect = document.getElementById("period-select");
        var summary = document.getElementById("scope-summary");
        var coverage = document.getElementById("press-coverage");
        var topKeys = document.getElementById("top-keys");
        var emptyNote = document.getElementById("empty-note");
        var tip = document.getElementById("key-tip");
        var lastPeriod = null;
        filterInput = document.getElementById("command-filter");
        if (filterInput) {
            filterInput.addEventListener("input", function () {
                var section = sectionsById[modeSelect.value] || sectionsById.all;
                if (section) applyFocusToTable(section);
            });
        }

        var allSections = [];
        var sectionsById = Object.create(null);
        var data = null;

        /* a chip showing the focused key, so it can be cleared by mouse */
        var chip = document.createElement("button");
        chip.type = "button";
        chip.className = "focus-chip";
        chip.id = "focus-chip";
        chip.hidden = true;
        chip.addEventListener("click", function () {
            focusKey = null;
            focusNames = null;
            render();
        });
        var statusLine = document.querySelector(".status");
        if (statusLine) statusLine.appendChild(chip);

        function updateChip() {
            chip.hidden = !focusKey;
            if (focusKey) {
                var related = focusRelated ? Object.keys(focusRelated).length : 0;
                chip.textContent = (focusNames || [focusKey]).join(" / ") + " \u00d7";
                chip.title = related + " related keys; click to clear";
            }
        }

        function canvasCapAt(event) {
            var rect = canvas.getBoundingClientRect();
            var dpr = window.devicePixelRatio || 1;
            var sx = canvas.width / dpr / rect.width;
            var sy = canvas.height / dpr / rect.height;
            var x = (event.clientX - rect.left) * sx;
            var y = (event.clientY - rect.top) * sy;
            for (var i = 0; i < keyBoxes.length; i++) {
                var b = keyBoxes[i];
                if (x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h) {
                    return b;
                }
            }
            return null;
        }

        canvas.addEventListener("click", function (event) {
            var cap = canvasCapAt(event);
            if (!cap) return;
            if (focusKey && focusNames && cap.names[0] === focusNames[0]) {
                focusKey = null;
                focusNames = null;
            } else {
                focusKey = cap.names[0];
                focusNames = cap.names.slice();
            }
            render();
        });

        document.addEventListener("keydown", function (event) {
            if (event.key === "Escape" && focusKey) {
                focusKey = null;
                focusNames = null;
                render();
            }
        });

        readTables();
        history = loadHistory();
        Array.prototype.forEach.call(document.querySelectorAll("section[data-mode]"),
                                     function (section) {
                                         allSections.push(section);
                                         sectionsById[section.getAttribute("data-mode")] =
                                             section;
                                         var table = section.querySelector("table");
                                         if (table) makeSortable(table);
                                     });

        /* the character table sorts on its own: it has no Shortcut column
           and it must not drag the per-mode tables into a new order */
        var charTable = document.getElementById("char-table");
        if (charTable) makeSortable(charTable, charSortState, false);


        function showSection(mode) {
            Array.prototype.forEach.call(allSections, function (section) {
                section.hidden = section.getAttribute("data-mode") !== mode;
            });
        }

        /* ---------- exclusion checklist wiring ---------- */

        var excludeList = document.getElementById("exclude-list");
        var excludeFilter = document.getElementById("exclude-filter");
        var excludeClear = document.getElementById("exclude-clear");
        var excludeSummary = document.getElementById("exclude-summary");
        var excludeTotal = excludeList ? buildExcludeList(excludeList) : 0;

        function updateExcludeSummary() {
            var ticked = 0;
            Object.keys(excluded).forEach(function () { ticked += 1; });
            excludedCount = ticked;
            if (excludeSummary) {
                excludeSummary.textContent = ticked
                    ? ticked + " of " + excludeTotal + " ticked"
                    : "none";
            }
        }

        /* Drop the cached views and redraw everything from the new filter. */
        function invalidate() {
            excludeGeneration += 1;
            lastPeriod = null;
            allSections.forEach(function (section) {
                section.dataset.built = "";
            });
            render();
        }

        if (excludeList) {
            excludeList.addEventListener("change", function (event) {
                var box = event.target;
                if (!box || box.type !== "checkbox") return;
                if (box.checked) excluded[box.value] = true;
                else delete excluded[box.value];
                updateExcludeSummary();
                invalidate();
            });
        }

        if (excludeFilter && excludeList) {
            excludeFilter.addEventListener("input", function () {
                var query = excludeFilter.value.trim().toLowerCase();
                Array.prototype.forEach.call(excludeList.children,
                                            function (item) {
                    item.hidden = query &&
                        item.getAttribute("data-command").indexOf(query) < 0;
                });
            });
        }

        if (excludeClear && excludeList) {
            excludeClear.addEventListener("click", function () {
                Array.prototype.forEach.call(
                    excludeList.querySelectorAll("input[type=checkbox]"),
                    function (box) { box.checked = false; });
                excluded = Object.create(null);
                if (excludeFilter) excludeFilter.value = "";
                Array.prototype.forEach.call(excludeList.children,
                                            function (item) {
                    item.hidden = false;
                });
                updateExcludeSummary();
                invalidate();
            });
        }

        updateExcludeSummary();

        function render() {
            var mode = modeSelect.value;
            var period = periodSelect ? periodSelect.value : "now";

            if (period !== lastPeriod) {
                data = periodModeCounts(period);
                refreshModeStats(data);
                Array.prototype.forEach.call(allSections, function (section) {
                    section.dataset.built = "";
                });
                lastPeriod = period;
            }

            showSection(mode);
            var section = sectionsById[mode] || sectionsById.all;
            if (section && section.dataset.built !== "1") {
                rebuildSection(section, data, period);
                section.dataset.built = "1";
            }
            /* the typed-character table sits below the mode tables and
               follows the same period (and the same Exclude list) */
            refreshCharTable(period);

            /* the focused key and the keys it is used with come from the
               rows that are on screen, so they follow the mode and period */
            focusRelated = null;
            if (focusKey) {
                if (!focusNames) focusNames = [focusKey];
                var graph = buildKeyGraph(section);
                var neighbours = null;
                focusNames.forEach(function (name) {
                    var links = graph[name];
                    if (!links) return;
                    neighbours = neighbours || Object.create(null);
                    Object.keys(links).forEach(function (other) {
                        neighbours[other] = true;
                    });
                });
                var rows = section.querySelectorAll("tbody tr");
                var matching = 0;
                for (var r = 0; r < rows.length; r++) {
                    if (rowMatchesFocus(rows[r])) matching++;
                }
                if (!matching) {
                    focusKey = null;          /* the key is not used here */
                    focusNames = null;
                } else {
                    focusRelated = neighbours || Object.create(null);
                }
            }
            applyFocusToTable(section);
            updateChip();

            var bag = bagFor(mode, period);
            var stats = draw(canvas, bag, scaleSelect ? scaleSelect.value : "sqrt",
                             focusKey, focusNames, focusRelated);

            var selection = mode === "all" ? unionOf(data) : (data[mode] || {});
            var grand = 0;
            Object.keys(selection).forEach(function (command) {
                grand += selection[command] || 0;
            });
            if (coverage) {
                var unmapped = Math.max(0, grand - stats.total);
                coverage.textContent = stats.total.toLocaleString() + " of " +
                    grand.toLocaleString() + " presses mapped to keys" +
                    (unmapped
                     ? " (" + unmapped.toLocaleString() + " without a binding)"
                     : "");
            }
            if (topKeys) {
                topKeys.innerHTML = "";
                var byLabel = Object.create(null);
                Object.keys(bag).forEach(function (name) {
                    if (bag[name] <= 0) return;
                    var label = displayKeyName(name);
                    byLabel[label] = (byLabel[label] || 0) + bag[name];
                });
                var ranked = Object.keys(byLabel).map(function (label) {
                    return [label, byLabel[label]];
                }).sort(function (a, b) { return b[1] - a[1]; })
                    .slice(0, 6);
                if (stats.max > 0 && ranked.length) {
                    topKeys.hidden = false;
                    ranked.forEach(function (pair) {
                        var li = document.createElement("li");
                        li.textContent = pair[0] + " \u00b7 " +
                            pair[1].toLocaleString();
                        topKeys.appendChild(li);
                    });
                } else {
                    topKeys.hidden = true;
                }
            }

            canvas.hidden = stats.max === 0;
            emptyNote.hidden = stats.max !== 0;
            if (stats.max === 0) {
                emptyNote.textContent = mode === "all"
                    ? "no keyboard shortcuts recorded"
                    : "no keyboard shortcuts in " + mode;
            }
            if (summary) {
                var label = (mode === "all" ? "all modes" : mode) +
                    (period === "now" ? "" : " \u00b7 " + period);
                if (focusKey) {
                    /* every number on this line is about the focused key */
                    var onKey = 0;
                    (focusNames || [focusKey]).forEach(function (name) {
                        onKey += bag[name] || 0;
                    });
                    var share = stats.total ? onKey * 100 / stats.total : 0;
                    summary.textContent = label + " \u00b7 " +
                        (focusNames || [focusKey]).join(" / ") + " \u00b7 " +
                        number(onKey) + " presses (" + share.toFixed(1) +
                        "% of " + number(stats.total) + ") \u00b7 " +
                        matching + (matching === 1 ? " command" : " commands");
                } else {
                    summary.textContent = label + " \u00b7 " +
                        stats.total.toLocaleString() + " presses";
                }
            }
            tip.hidden = true;
        }

        canvas.addEventListener("mousemove", function (event) {
            var rect = canvas.getBoundingClientRect();
            var dpr = window.devicePixelRatio || 1;
            var sx = canvas.width / dpr / rect.width;
            var sy = canvas.height / dpr / rect.height;
            var x = (event.clientX - rect.left) * sx;
            var y = (event.clientY - rect.top) * sy;
            var hit = null;
            for (var i = 0; i < keyBoxes.length; i++) {
                var b = keyBoxes[i];
                if (x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h) {
                    hit = b;
                    break;
                }
            }
            if (!hit) { tip.hidden = true; canvas.style.cursor = "default"; return; }
            canvas.style.cursor = "pointer";
            tip.hidden = false;
            tip.innerHTML = "<b>" + hit.names.join(" / ") + "</b> " +
                hit.value.toLocaleString() + " presses" +
                (hit.share ? " \u00b7 " + (hit.share * 100).toFixed(1) + "%" : "");
            var left = event.clientX - rect.left + 14;
            var top = event.clientY - rect.top + 14;
            if (left + tip.offsetWidth > rect.width) left = rect.width - tip.offsetWidth - 8;
            tip.style.left = left + "px";
            tip.style.top = top + "px";
        });
        canvas.addEventListener("mouseleave", function () { tip.hidden = true; });

        modeSelect.addEventListener("change", render);
        if (scaleSelect) scaleSelect.addEventListener("change", render);
        if (periodSelect) periodSelect.addEventListener("change", render);
        var resizeTimer = null;
        window.addEventListener("resize", function () {
            clearTimeout(resizeTimer);
            resizeTimer = setTimeout(render, 120);
        });
        render();
    }

    if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", boot);
    } else {
        boot();
    }
}());

/* ---------- relationship graph ---------- */

/* The unbound graph is a concentric force layout: major modes on the inner
 * ring, the commands they ran on the middle ring, the characters those
 * commands typed on the outer ring.  Each mode owns an angular sector
 * sized by how many nodes it has, and same-ring nodes repel each other, so
 * the rings stay evenly spread instead of collapsing into a clump.  The
 * data island holds one tab-separated record per line; everything here is
 * inline, so the report stays a single self-contained file. */
(function () {
    "use strict";

    var island = document.getElementById("graph-data");
    var canvas = document.getElementById("unbound-graph");
    var tip = document.getElementById("graph-tip");
    var fallback = document.getElementById("graph-fallback");
    if (!island || !canvas || !canvas.getContext) { return; }

    var ctx = canvas.getContext("2d");

    function fail() {
        if (canvas.parentNode) { canvas.parentNode.hidden = true; }
        if (fallback) { fallback.hidden = false; }
    }

    /* ---- records ----
       The island is the all-time view: one record per mode, command and
       typed character.  A period view is the part of that island that
       falls inside the period, so nothing here has to be recomputed in
       Emacs: the history payload already holds the presses of every period
       and the keys really pressed during it. */

    function parseRecords(text) {
        var out = [];
        (text || "").split("\n").forEach(function (line) {
            if (!line) { return; }
            var fields = line.split("\t");
            var count = parseInt(fields[2], 10);
            if (!fields[1] || isNaN(count)) { return; }
            out.push({
                kind: fields[0],
                mode: fields[1],
                count: count,
                label: fields[3] || "",
                parent: fields[4] || ""
            });
        });
        return out;
    }

    var islandRecords = parseRecords(island.textContent);
    if (!islandRecords.length) { fail(); return; }

    var historyData = null;
    var periodIndex = Object.create(null);
    (function () {
        var node = document.getElementById("keyfreq-data");
        if (!node) { return; }
        try {
            historyData = JSON.parse(node.textContent);
        } catch (e) {
            historyData = null;
            return;
        }
        historyData.periods.forEach(function (period, i) {
            periodIndex[period] = i;
        });
    }());

    /* A command that typed characters owns them; every other command the
       island kept has no key binding at all.  Both facts hold for any
       period, because a period is a subset of all time. */
    var charOwners = Object.create(null);
    var unbound = Object.create(null);
    islandRecords.forEach(function (record) {
        if (record.kind === "C" && record.parent) {
            charOwners[record.mode + "\u0001" + record.parent] = true;
        }
    });
    islandRecords.forEach(function (record) {
        if (record.kind !== "K") { return; }
        var id = record.mode + "\u0001" + record.label;
        if (!charOwners[id]) { unbound[id] = true; }
    });

    /* A typed character is one non-ASCII character; an emoji arrives as a
       surrogate pair, which is still one character in Emacs. */
    function typedChar(name) {
        if (typeof name !== "string" || !name.length) { return false; }
        if (name.length === 1) { return name.charCodeAt(0) >= 0x80; }
        return name.length === 2 &&
            name.charCodeAt(0) >= 0xD800 && name.charCodeAt(0) <= 0xDBFF;
    }

    var periodRecordCache = Object.create(null);

    function recordsForPeriod(period) {
        if (!historyData || period === "now") { return islandRecords; }
        if (periodRecordCache[period]) { return periodRecordCache[period]; }
        var p = periodIndex[period];
        if (p === undefined) { return islandRecords; }

        var names = historyData.names;
        var counts = Object.create(null);    /* mode -> command -> presses */
        var chars = Object.create(null);     /* mode -> command -> char -> count */
        var rows = historyData.rows;
        var i;
        var row;
        var mode;
        var command;
        for (i = 0; i < rows.length; i += 1) {
            row = rows[i];
            if (row[0] !== p) { continue; }
            mode = names[row[1]];
            command = names[row[2]];
            if (!mode || !command) { continue; }
            var bag = counts[mode] || (counts[mode] = Object.create(null));
            bag[command] = (bag[command] || 0) + row[3];
        }

        var keyRows = historyData.keyRows || [];
        var keyNames = historyData.keyNames || [];
        for (i = 0; i < keyRows.length; i += 1) {
            var keyRow = keyRows[i];
            if (keyRow.length < 5 || keyRow[0] !== p) { continue; }
            mode = names[keyRow[1]];
            command = names[keyRow[2]];
            var keyLabel = keyNames[keyRow[3]];
            if (!mode || !command || !typedChar(keyLabel)) { continue; }
            if (!counts[mode] || !counts[mode][command]) { continue; }
            var byCommand = chars[mode] || (chars[mode] = Object.create(null));
            var entries = byCommand[command] ||
                (byCommand[command] = Object.create(null));
            entries[keyLabel] = (entries[keyLabel] || 0) + keyRow[4];
        }

        var records = [];
        Object.keys(counts).forEach(function (modeName) {
            var bag = counts[modeName];
            var total = 0;
            var nodes = [];
            Object.keys(bag).forEach(function (name) {
                total += bag[name];
                var typed = chars[modeName] && chars[modeName][name];
                if (typed) {
                    /* the characters hang off the command that typed them,
                       so the command is drawn even when it has a binding */
                    Object.keys(typed).forEach(function (label) {
                        nodes.push({
                            kind: "C", mode: modeName, count: typed[label],
                            label: label, parent: name
                        });
                    });
                    nodes.push({
                        kind: "K", mode: modeName, count: bag[name],
                        label: name, parent: ""
                    });
                } else if (unbound[modeName + "\u0001" + name]) {
                    nodes.push({
                        kind: "K", mode: modeName, count: bag[name],
                        label: name, parent: ""
                    });
                }
            });
            if (nodes.length) {
                records.push({
                    kind: "M", mode: modeName, count: total,
                    label: "", parent: ""
                });
                Array.prototype.push.apply(records, nodes);
            }
        });
        periodRecordCache[period] = records;
        return records;
    }

    /* ---- layout ---- */

    var nodes = [];
    var links = [];
    var byId = Object.create(null);
    var maxMode = 1;
    var maxItem = 1;
    var radii = [0, 0, 0];

    function build(records) {
        nodes = [];
        links = [];
        byId = Object.create(null);
        maxMode = 1;
        maxItem = 1;

        records.forEach(function (record) {
            if (record.kind === "M") {
                var hub = {
                    id: "mode:" + record.mode, label: record.mode, kind: "mode",
                    count: record.count, mode: record.mode, r: 0
                };
                nodes.push(hub);
                byId[hub.id] = hub;
                if (record.count > maxMode) { maxMode = record.count; }
            } else {
                var nodeId = "mode:" + record.mode + "::" + record.label;
                var node = {
                    id: nodeId, label: record.label,
                    kind: record.kind === "C" ? "char" : "command",
                    count: record.count, mode: record.mode,
                    parent: record.parent, r: 0
                };
                nodes.push(node);
                byId[nodeId] = node;
                if (record.count > maxItem) { maxItem = record.count; }
            }
        });

        if (!nodes.length) { return false; }

        nodes.forEach(function (node) {
            if (node.kind === "mode") {
                node.r = 6 + 16 * Math.sqrt(node.count / maxMode);
            } else if (node.kind === "char") {
                node.r = Math.max(10, 5 + 10 * Math.sqrt(node.count / maxItem));
            } else {
                node.r = 4 + 12 * Math.sqrt(node.count / maxItem);
            }
            node.level = node.kind === "mode" ? 0 : (node.kind === "char" ? 2 : 1);
            node.vx = 0;
            node.vy = 0;
            node.held = false;
        });

        /* mode -> command -> character: a character hangs off the command
         * that typed it.  A character whose command was not kept falls
         * back to its mode hub. */
        nodes.forEach(function (node) {
            if (node.kind === "mode") { return; }
            var source = "mode:" + node.mode;
            if (node.parent) {
                var parentId = "mode:" + node.mode + "::" + node.parent;
                if (byId[parentId]) { source = parentId; }
            }
            links.push({ source: source, target: node.id, weight: node.count });
        });

        var modes = nodes.filter(function (node) { return node.kind === "mode"; });
        var itemCount = nodes.length - modes.length;
        /* room for one node every ~15px around the middle ring */
        var chord = Math.max(200, (itemCount * 15) / (2 * Math.PI));
        /* the three rings keep a readable ratio: the mode ring would
         * otherwise shrink to a dot inside a very wide command ring */
        radii = [Math.round(chord * 0.5), chord, chord + 95];
        var twoPi = Math.PI * 2;
        var step = twoPi / Math.max(itemCount, 1);
        var cursor = 0;

        modes.forEach(function (modeNode) {
            var kids = nodes.filter(function (node) {
                return node.kind === "command" && node.mode === modeNode.label;
            });
            var chars = nodes.filter(function (node) {
                return node.kind === "char" && node.mode === modeNode.label;
            });
            var weight = Math.max(1, kids.length + chars.length);
            var span = step * weight;
            modeNode.angle = cursor + span / 2;
            kids.forEach(function (kid, index) {
                kid.angle = cursor + span * (index + 0.5) / kids.length;
            });
            cursor += span;
        });

        /* characters sit beside the command that typed them */
        nodes.forEach(function (node) {
            if (node.kind !== "char") { return; }
            var parent = node.parent
                ? byId["mode:" + node.mode + "::" + node.parent] : null;
            var hub = byId["mode:" + node.mode];
            var base = parent ? parent.angle : (hub ? hub.angle : 0);
            var siblings = nodes.filter(function (other) {
                return other.kind === "char" &&
                    other.mode === node.mode && other.parent === node.parent;
            });
            var index = siblings.indexOf(node);
            var spread = 0.08;
            node.angle = base + (index - (siblings.length - 1) / 2) * spread;
        });

        nodes.forEach(function (node) {
            var radius = radii[node.level];
            var angle = typeof node.angle === "number" ? node.angle : 0;
            node.x = Math.cos(angle) * radius;
            node.y = Math.sin(angle) * radius;
        });

        return true;
    }

    var width = 0;
    var height = 0;
    var dpr = 1;
    var alpha = 1;
    var view = { k: 1, x: 0, y: 0 };
    var hover = null;
    var neighbours = Object.create(null);
    var dragging = null;
    var panning = null;
    /* the first wake() starts the loop; running stays false until then */
    var running = false;
    var fitted = false;

    function resize() {
        dpr = window.devicePixelRatio || 1;
        var rect = canvas.getBoundingClientRect();
        width = rect.width || 900;
        height = rect.height || 560;
        canvas.width = Math.round(width * dpr);
        canvas.height = Math.round(height * dpr);
        draw();
    }

    function toWorld(px, py) {
        return {
            x: (px - width / 2 - view.x) / view.k,
            y: (py - height / 2 - view.y) / view.k
        };
    }

    function simulate() {
        var i;
        var j;
        var a;
        var b;
        var dx;
        var dy;
        var d;
        var need;
        var push;

        /* radial springs hold every node on its ring */
        nodes.forEach(function (node) {
            if (node.held) { return; }
            var radius = Math.sqrt(node.x * node.x + node.y * node.y) || 1;
            var pull = (radii[node.level] - radius) * 0.06;
            node.vx += node.x / radius * pull;
            node.vy += node.y / radius * pull;
        });

        /* nodes on the same ring repel each other, so a ring spreads its
         * nodes instead of stacking them.  Every typed character is drawn,
         * so a report can hold thousands of nodes; a grid keeps the
         * repulsion local instead of comparing every pair. */
        var cell = 64;
        var grid = Object.create(null);
        nodes.forEach(function (node, index) {
            var gx = Math.floor(node.x / cell);
            var gy = Math.floor(node.y / cell);
            var bucket = grid[node.level + ":" + gx + ":" + gy];
            if (bucket) { bucket.push(index); } else {
                grid[node.level + ":" + gx + ":" + gy] = [index];
            }
        });
        for (i = 0; i < nodes.length; i += 1) {
            a = nodes[i];
            var ax = Math.floor(a.x / cell);
            var ay = Math.floor(a.y / cell);
            for (var ox = -1; ox <= 1; ox += 1) {
                for (var oy = -1; oy <= 1; oy += 1) {
                    var near = grid[a.level + ":" + (ax + ox) + ":" + (ay + oy)];
                    if (!near) { continue; }
                    for (var k = 0; k < near.length; k += 1) {
                        j = near[k];
                        if (j <= i) { continue; }
                        b = nodes[j];
                        if (a.level !== b.level) { continue; }
                        dx = b.x - a.x;
                        dy = b.y - a.y;
                        d = Math.sqrt(dx * dx + dy * dy);
                        if (d < 0.01) {
                            dx = 0.01 * (1 + (j % 5));
                            dy = 0.01;
                            d = Math.sqrt(dx * dx + dy * dy);
                        }
                        need = a.r + b.r + 8;
                        if (d >= need) { continue; }
                        push = (need - d) * 0.25;
                        a.vx -= dx / d * push;
                        a.vy -= dy / d * push;
                        if (!b.held) {
                            b.vx += dx / d * push;
                            b.vy += dy / d * push;
                        }
                    }
                }
            }
        }

        nodes.forEach(function (node) {
            if (node.held) { return; }
            node.vx *= 0.9;
            node.vy *= 0.9;
            node.x += node.vx * alpha;
            node.y += node.vy * alpha;
        });
    }

    function nodeColor(node) {
        if (node.kind === "mode") { return "#1f2937"; }
        return node.kind === "char" ? "#d97706" : "#64748b";
    }

    function labelFits(rect, occupied) {
        for (var i = 0; i < occupied.length; i += 1) {
            var other = occupied[i];
            if (rect.x < other.x + other.w && rect.x + rect.w > other.x &&
                rect.y < other.y + other.h && rect.y + rect.h > other.y) {
                return false;
            }
        }
        return true;
    }

    function drawLabel(node, alphaValue, occupied) {
        var scale = 1 / view.k;
        var size = (node.kind === "mode" ? 12 : 11) * scale;
        ctx.font = (node.kind === "mode" ? "600 " : "") + size +
            "px -apple-system, Helvetica, Arial, sans-serif";
        ctx.textBaseline = "middle";
        if (node.kind === "char") {
            ctx.fillStyle = "rgba(255,255,255," + alphaValue + ")";
            ctx.textAlign = "center";
            ctx.fillText(node.label, node.x, node.y + 0.5 * scale);
            return;
        }
        var rectWidth = ctx.measureText(node.label).width;
        var rect = {
            x: node.x + node.r + 4 * scale,
            y: node.y - size / 2 - 2 * scale,
            w: rectWidth,
            h: size + 4 * scale
        };
        if (!labelFits(rect, occupied)) { return; }
        occupied.push(rect);
        ctx.fillStyle = "rgba(55,65,81," + alphaValue + ")";
        ctx.textAlign = "left";
        ctx.fillText(node.label, rect.x, node.y);
    }

    function draw() {
        ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
        ctx.clearRect(0, 0, width, height);
        ctx.translate(width / 2 + view.x, height / 2 + view.y);
        ctx.scale(view.k, view.k);

        var hot = hover ? byId[hover] : null;

        /* Only the part of the world the canvas can show is drawn.  With
         * every typed character on the page the node list is long, and
         * measuring labels for nodes outside the viewport would make
         * zooming crawl. */
        var margin = 40 / view.k;
        var left = (-width / 2 - view.x) / view.k - margin;
        var right = (width / 2 - view.x) / view.k + margin;
        var top = (-height / 2 - view.y) / view.k - margin;
        var bottom = (height / 2 - view.y) / view.k + margin;
        var shown = nodes.filter(function (node) {
            return node.x + node.r >= left && node.x - node.r <= right &&
                node.y + node.r >= top && node.y - node.r <= bottom;
        });

        /* faint guide rings, so the three layers stay legible */
        ctx.strokeStyle = "rgba(120,120,130,.12)";
        ctx.lineWidth = 1 / view.k;
        radii.forEach(function (radius) {
            ctx.beginPath();
            ctx.arc(0, 0, radius, 0, Math.PI * 2);
            ctx.stroke();
        });

        ctx.strokeStyle = "rgba(120,120,130,.35)";
        ctx.beginPath();
        ctx.moveTo(-8, 0);
        ctx.lineTo(8, 0);
        ctx.moveTo(0, -8);
        ctx.lineTo(0, 8);
        ctx.stroke();

        links.forEach(function (link) {
            var s = byId[link.source];
            var t = byId[link.target];
            if (!s || !t) { return; }
            var lit = hot && (link.source === hot.id || link.target === hot.id);
            var toChar = t.kind === "char";
            ctx.strokeStyle = lit ? "rgba(176,0,0,.55)"
                : (toChar ? "rgba(217,119,6,.4)" : "rgba(120,120,130,.2)");
            ctx.lineWidth = lit ? 1.6 : 1;
            ctx.beginPath();
            ctx.moveTo(s.x, s.y);
            ctx.lineTo(t.x, t.y);
            ctx.stroke();
        });

        var occupied = shown.map(function (node) {
            return { x: node.x - node.r, y: node.y - node.r, w: node.r * 2, h: node.r * 2 };
        });

        shown.forEach(function (node) {
            var dim = hot && node.id !== hot.id && !neighbours[node.id];
            ctx.globalAlpha = dim ? 0.25 : 1;
            ctx.beginPath();
            ctx.arc(node.x, node.y, node.r, 0, Math.PI * 2);
            ctx.fillStyle = nodeColor(node);
            ctx.fill();
            if (node.id === hover) {
                ctx.strokeStyle = "#b00000";
                ctx.lineWidth = 1.5 / view.k;
                ctx.stroke();
            }
            var showLabel = node.id === hover || neighbours[node.id] ||
                (view.k >= 1.15 && node.r * view.k >= 7);
            if (showLabel) { drawLabel(node, dim ? 0.35 : 1, occupied); }
            ctx.globalAlpha = 1;
        });
    }

    function fitView() {
        var minX = Infinity;
        var minY = Infinity;
        var maxX = -Infinity;
        var maxY = -Infinity;
        nodes.forEach(function (node) {
            minX = Math.min(minX, node.x - node.r - 4);
            maxX = Math.max(maxX, node.x + node.r + 4);
            minY = Math.min(minY, node.y - node.r - 4);
            maxY = Math.max(maxY, node.y + node.r + 4);
        });
        var pad = 30;
        var spanX = maxX - minX || 1;
        var spanY = maxY - minY || 1;
        view.k = Math.min((width - pad * 2) / spanX, (height - pad * 2) / spanY, 1.6);
        view.x = -(minX + maxX) / 2 * view.k;
        view.y = -(minY + maxY) / 2 * view.k;
        draw();
    }

    function loop() {
        if (!running) { return; }
        if (alpha > 0.02) {
            simulate();
            alpha *= 0.985;
            draw();
        } else {
            if (!fitted) {
                fitted = true;
                fitView();
            }
            running = false;
        }
        if (running) { window.requestAnimationFrame(loop); }
    }

    function wake(strength) {
        alpha = Math.max(alpha, strength);
        if (!running) {
            running = true;
            window.requestAnimationFrame(loop);
        }
    }

    function pick(px, py) {
        var world = toWorld(px, py);
        var best = null;
        var bestD = Infinity;
        nodes.forEach(function (node) {
            var dx = node.x - world.x;
            var dy = node.y - world.y;
            var d = Math.sqrt(dx * dx + dy * dy);
            if (d <= node.r + 4 && d < bestD) {
                best = node;
                bestD = d;
            }
        });
        return best;
    }

    function updateHover(node, px, py) {
        neighbours = Object.create(null);
        if (node) {
            links.forEach(function (link) {
                if (link.source === node.id) { neighbours[link.target] = true; }
                if (link.target === node.id) { neighbours[link.source] = true; }
            });
        }
        hover = node ? node.id : null;
        if (tip) {
            if (node) {
                tip.hidden = false;
                tip.textContent = node.label + " · " + node.count + " presses";
                tip.style.left = px + "px";
                tip.style.top = py + "px";
            } else {
                tip.hidden = true;
            }
        }
        draw();
    }

    canvas.addEventListener("pointerdown", function (event) {
        var node = pick(event.offsetX, event.offsetY);
        canvas.setPointerCapture(event.pointerId);
        if (node) {
            /* held, not fixed: letting go returns the node to the layout */
            node.held = true;
            dragging = node;
            node.vx = 0;
            node.vy = 0;
            wake(0.6);
        } else {
            panning = {
                x: event.clientX,
                y: event.clientY,
                vx: view.x,
                vy: view.y
            };
        }
    });

    canvas.addEventListener("pointermove", function (event) {
        var px = event.offsetX;
        var py = event.offsetY;
        if (dragging) {
            var world = toWorld(px, py);
            dragging.x = world.x;
            dragging.y = world.y;
            dragging.vx = 0;
            dragging.vy = 0;
            draw();
            return;
        }
        if (panning) {
            view.x = panning.vx + (event.clientX - panning.x);
            view.y = panning.vy + (event.clientY - panning.y);
            draw();
            return;
        }
        updateHover(pick(px, py), px, py);
    });

    function release(event) {
        if (dragging) {
            dragging.held = false;
            dragging = null;
            wake(0.4);
        }
        panning = null;
        if (event && canvas.releasePointerCapture) {
            try { canvas.releasePointerCapture(event.pointerId); } catch (e) { /* ignore */ }
        }
    }

    canvas.addEventListener("pointerup", release);
    canvas.addEventListener("pointercancel", release);
    canvas.addEventListener("pointerleave", function () {
        updateHover(null, 0, 0);
    });

    canvas.addEventListener("wheel", function (event) {
        event.preventDefault();
        var factor = Math.exp(-event.deltaY * 0.0015);
        var next = Math.min(4, Math.max(0.25, view.k * factor));
        var px = event.offsetX - width / 2;
        var py = event.offsetY - height / 2;
        view.x = px - (px - view.x) * (next / view.k);
        view.y = py - (py - view.y) * (next / view.k);
        view.k = next;
        draw();
    }, { passive: false });

    canvas.addEventListener("dblclick", function () {
        nodes.forEach(function (node) {
            var radius = radii[node.level];
            node.x = Math.cos(node.angle) * radius;
            node.y = Math.sin(node.angle) * radius;
            node.vx = 0;
            node.vy = 0;
            node.held = false;
        });
        fitted = false;
        wake(0.9);
    });

    /* The card follows the report's Period menu: the same island is cut
     * down to the presses and keys the chosen period really holds. */
    var wrap = canvas.parentNode;
    var legend = document.querySelector(".graph-legend");
    var emptyNote = document.getElementById("graph-period-empty");
    var periodSelect = document.getElementById("period-select");

    function periodLabel(period) {
        if (periodSelect) {
            var option = periodSelect.options[periodSelect.selectedIndex];
            if (option) { return option.textContent; }
        }
        return period === "now" ? "all time" : period;
    }

    function describe(period) {
        var modes = 0;
        var chars = 0;
        var commands = 0;
        nodes.forEach(function (node) {
            if (node.kind === "mode") { modes += 1; }
            else if (node.kind === "char") { chars += 1; }
            else { commands += 1; }
        });
        canvas.setAttribute("data-period", period);
        canvas.setAttribute(
            "aria-label",
            "Relationship graph, " + periodLabel(period) + ": " + modes +
            (modes === 1 ? " mode, " : " modes, ") + commands +
            (commands === 1 ? " command, " : " commands, ") + chars +
            (chars === 1 ? " typed character" : " typed characters") + "."
        );
    }

    function apply(period) {
        var drawn = build(recordsForPeriod(period));
        hover = null;
        neighbours = Object.create(null);
        dragging = null;
        panning = null;
        view = { k: 1, x: 0, y: 0 };
        alpha = 1;
        fitted = false;
        if (emptyNote) { emptyNote.hidden = drawn; }
        if (wrap) { wrap.hidden = !drawn; }
        if (legend) { legend.hidden = !drawn; }
        if (fallback) { fallback.hidden = true; }
        if (!drawn) {
            canvas.setAttribute("data-period", period);
            canvas.setAttribute(
                "aria-label",
                "Relationship graph, " + periodLabel(period) +
                ": nothing outside the keyboard"
            );
            return;
        }
        resize();
        settleLocal(120);
        if (alpha <= 0.02) {
            fitted = true;      /* a static view has no loop to fit it later */
            fitView();
        }
        draw();
        wake(0);
        describe(period);
    }

    if (periodSelect) {
        periodSelect.addEventListener("change", function () {
            apply(periodSelect.value);
        });
    }
    window.addEventListener("resize", resize);
    window.addEventListener("load", function () { wake(1); });

    /* settle locally before the first frame: a background tab (or a
     * headless capture) may never deliver a second animation frame, and the
     * rings should already look like rings when that happens */
    function settleLocal(steps) {
        var i;
        for (i = 0; i < steps && alpha > 0.02; i += 1) {
            simulate();
            alpha *= 0.95;
        }
    }

    apply(periodSelect ? periodSelect.value : "now");
}());

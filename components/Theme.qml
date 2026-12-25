/*
 * Copyright (c) 2026 Ronin-CK
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import QtQuick
import Quickshell
import Quickshell.Io

Scope {
    id: root

    // Config files. The shipped config.toml holds every default; the user
    // file only needs the keys it wants to override.
    readonly property string configHome: Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")
    readonly property string userPath: configHome + "/qsshot/config.toml"
    readonly property string defaultPath: Quickshell.shellDir.toString().replace(/^file:\/\//, "") + "/config.toml"

    property var defaults: ({
    })
    property var user: ({
    })
    // Merged config. Section keys are flattened: [bar] text -> barText.
    readonly property var source: Object.assign({
    }, defaults, user)
    // Both files read (or the user file found missing): values like freeze
    // are final. shell.qml waits for this before grabbing the stills.
    property bool defaultsLoaded: false
    property bool userLoaded: false
    readonly property bool ready: defaultsLoaded && userLoaded

    // Colours come only from config.toml. "transparent" is just the
    // placeholder shown for the instant before the file has loaded.
    readonly property color accent: _color("accent")
    readonly property color accentText: _color("accentText")
    readonly property color barBackground: _color("barBackground")
    readonly property color barBorder: _color("barBorder")
    readonly property color barText: _color("barText")
    readonly property color barShadow: _color("barShadow")
    // No [toggle] background key = follow the accent colour.
    readonly property color toggleBackground: _get("toggleBackground", accent)
    readonly property color toggleShadow: _color("toggleShadow")
    readonly property color toggleEdit: _color("toggleEdit")
    readonly property color toggleTemp: _color("toggleTemp")
    readonly property color toggleLens: _color("toggleLens")
    readonly property color toggleOcr: _color("toggleOcr")
    readonly property color toggleUpload: _color("toggleUpload")
    readonly property color toggleTranslate: _color("toggleTranslate")
    readonly property color shareConnected: _color("shareConnected")
    readonly property color sharePending: _color("sharePending")
    readonly property color shareErrorIcon: _color("shareErrorIcon")
    readonly property color shareErrorBackground: _color("shareErrorBackground")

    readonly property real dimOpacity: _get("dimOpacity", 0.6)
    readonly property int borderRadius: _get("borderRadius", 10)
    readonly property int outlineThickness: _get("outlineThickness", 2)
    readonly property real bottomMargin: _get("bottomMargin", 60)
    readonly property bool animations: _bool("animations", true)
    // Still of each screen under the overlay (see FreezeScreen)
    readonly property bool freeze: _bool("freeze", true)
    // Mouse cursor in the screenshot (hidden by default; see qss_cursor_hide)
    readonly property bool cursor: _bool("cursor", false)
    // "builtin" (draw on the overlay), "satty" or "gradia"
    readonly property string annotationTool: _get("annotationTool", "builtin")
    // [edit] section: the built-in editor's shapes
    // "accent" (the default) or empty = the theme's accent colour
    readonly property color editColor: {
        const v = source.editColor;
        return v === undefined || v === null || v === "" || String(v).toLowerCase() === "accent" ? accent : _get("editColor", accent);
    }
    readonly property real editWidth: Math.max(1, Number(_get("editWidth", 4)) || 4)
    // Line width per tool ([edit] arrowWidth, ...): 0 or unset = editWidth
    function _toolWidth(key) {
        const v = Number(_get(key, 0)) || 0;
        return v > 0 ? Math.max(1, v) : editWidth;
    }
    readonly property real editArrowWidth: _toolWidth("editArrowWidth")
    readonly property real editLineWidth: _toolWidth("editLineWidth")
    readonly property real editBoxWidth: _toolWidth("editBoxWidth")
    readonly property real editCircleWidth: _toolWidth("editCircleWidth")
    readonly property real editBrushWidth: _toolWidth("editBrushWidth")
    // Rounded corners for new arrows and boxes; arrowHead "filled" or "open";
    // box "outline", "fill" or "blur" (the pills under the toolbar change them)
    // Shapes that start with Round on: true (all, the default), false
    // (none) or a list of "arrow", "line", "box"
    // The editor's first tool ([edit] tool): its toolbar name, as the op name
    readonly property string editTool: {
        const names = { "select": "select", "arrow": "arrow", "line": "line", "box": "rect", "circle": "ellipse", "brush": "brush", "text": "text", "highlight": "highlight", "marker": "marker", "eraser": "eraser" };
        return names[String(_get("editTool", "arrow")).trim().toLowerCase()] || "arrow";
    }
    readonly property var editRoundShapes: {
        const v = source.editRound;
        if (Array.isArray(v))
            return v.map((x) => String(x).trim().toLowerCase());
        return _bool("editRound", true) ? ["arrow", "line", "brush", "box"] : [];
    }
    readonly property string editArrowHead: String(_get("editArrowHead", "filled")) === "open" ? "open" : "filled"
    readonly property string editBox: ["fill", "blur"].indexOf(String(_get("editBox", "outline"))) !== -1 ? String(_get("editBox", "outline")) : "outline"
    // Corner radius of a rounded box and blur strength, in pixels
    readonly property real editRadius: Math.max(0, Number(_get("editRadius", 10)) || 0)
    readonly property real editBlur: Math.max(1, Number(_get("editBlur", 8)) || 8)
    // Text tool: size in pixels, background box on, font (fontconfig name)
    readonly property string editCircle: String(_get("editCircle", "outline")).trim().toLowerCase() === "fill" ? "fill" : "outline"
    // Eraser: "stroke" (removes whole shapes) or "pixels" (rubs out pixels
    // with a "circle" or "box" tip, editEraserSize px)
    readonly property string editEraser: String(_get("editEraser", "stroke")).trim().toLowerCase() === "pixels" ? "pixels" : "stroke"
    readonly property string editEraserShape: String(_get("editEraserShape", "circle")).trim().toLowerCase() === "box" ? "box" : "circle"
    readonly property real editEraserSize: Math.max(2, Math.min(200, Number(_get("editEraserSize", 20)) || 20))
    readonly property string editHighlight: String(_get("editHighlight", "box")).trim().toLowerCase() === "line" ? "line" : "box"
    readonly property real editHighlightHeight: Math.max(4, Number(_get("editHighlightHeight", 22)) || 22)
    readonly property real editHighlightOpacity: {
        const v = Number(_get("editHighlightOpacity", 0.4));
        return isNaN(v) ? 0.4 : Math.max(0.05, Math.min(1, v));
    }
    // Brush smoothing passes: false = off, true = the default 2, or 0 to 10
    readonly property int editSmooth: {
        const v = String(_get("editSmooth", 2)).trim().toLowerCase();
        if (v === "false")
            return 0;
        if (v === "true")
            return 2;
        return Math.max(0, Math.min(10, Math.round(Number(v)) || 0));
    }
    readonly property bool editStraighten: _bool("editStraighten", true)
    readonly property real editMarkerSize: Math.max(10, Number(_get("editMarkerSize", 28)) || 28)
    readonly property real editTextSize: Math.max(6, Number(_get("editTextSize", 20)) || 20)
    readonly property bool editTextBackground: _bool("editTextBackground", false)
    readonly property bool editShowBar: _bool("editShowBar", true)
    readonly property string editFont: String(_get("editFont", "Atkinson Hyperlegible Next")) || "Atkinson Hyperlegible Next"
    // Colours offered in the colour panel ("#RRGGBB" or "#RRGGBBAA" strings)
    // The accent colour always comes first (and isn't listed twice)
    readonly property var editPalette: {
        const list = Array.isArray(source.editPalette) && source.editPalette.length > 0 ? source.editPalette.map(String) : ["#ff3b30", "#ff9500", "#ffcc00", "#34c759", "#00c7be", "#007aff", "#af52de", "#ff2d55", "#ffffff", "#8e8e93", "#000000"];
        const acc = "#" + [accent.r, accent.g, accent.b].map((v) => Math.round(v * 255).toString(16).padStart(2, "0")).join("");
        return [acc].concat(list.filter((c) => c.toLowerCase().substr(0, 7) !== acc || (c.length > 7 && c.toLowerCase().substr(7) !== "ff")));
    }
    // [ocr] section; see config.toml. Empty = qss-ocr default.
    readonly property string ocrProvider: source.ocrProvider || ""
    readonly property string ocrEndpoint: source.ocrEndpoint || ""
    readonly property string ocrModel: source.ocrModel || ""
    readonly property string ocrPrompt: source.ocrPrompt || ""
    readonly property string ocrApiKeyEnv: source.ocrApiKeyEnv || ""
    readonly property string ocrTimeout: source.ocrTimeout !== undefined ? String(source.ocrTimeout) : ""
    readonly property bool ocrTidy: _bool("ocrTidy", true)
    readonly property string postSaveHook: source.hooksPostSaveHook || ""
    // [save] section. format: any format ImageMagick can write, or "ask".
    readonly property string saveDir: String(_get("saveDir", ""))
    readonly property string saveFormat: String(_get("saveFormat", "jpeg"))
    readonly property int saveQuality: _get("saveQuality", 0)
    // clipboard: "image" (the picture), "path" (where the file is) or "none".
    // "link" and "text" come only from Upload and OCR, never from config.
    readonly property string saveClipboard: String(_get("saveClipboard", "image"))
    readonly property bool saveStripMetadata: _bool("saveStripMetadata", true)
    // [region] ratio: "free" or "W:H" (normalised in shell.qml)
    readonly property string regionRatio: String(_get("regionRatio", "free"))
    // [region] minSize: smallest dragged region in pixels, 0 = no limit
    // [region] clickCapture: a click without a drag captures the monitor
    readonly property bool regionClickCapture: _bool("regionClickCapture", false)
    // [region] sizeGradient: white/accent bands in the drag size label
    readonly property bool regionSizeGradient: _bool("regionSizeGradient", true)
    // [region] sizeGradientSpeed: band speed multiplier (1 = 2.4 s a cycle)
    readonly property real regionSizeGradientSpeed: Number(_get("regionSizeGradientSpeed", 1)) > 0 ? Number(_get("regionSizeGradientSpeed", 1)) : 1
    // [region] sizeColor: colour of the size numbers
    readonly property color regionSizeColor: _get("regionSizeColor", "#ffffff")
    // [region] detect: outline found panels/pictures, click takes one
    readonly property bool regionDetect: _bool("regionDetect", true)
    // [region] snap: drag corners snap to found edges (Ctrl: off)
    readonly property bool regionSnap: _bool("regionSnap", true)
    readonly property int regionMinSize: Math.max(0, Math.round(Number(_get("regionMinSize", 20))) || 0)
    // [corners] section: rounded corners on the finished image. radius: 0,
    // pixels, "N%" or "auto" (normalised in shell.qml)
    readonly property string cornersRadius: String(_get("cornersRadius", 0))
    // "dynamic", or "#rrggbb"
    readonly property string cornersFill: {
        const v = _get("cornersFill", "dynamic");
        if (typeof v === "string" && !/^#[0-9a-fA-F]{6}$/.test(v)) {
            if (v.trim().toLowerCase() !== "dynamic")
                console.warn("qsshot: bad corner fill", v, "- using dynamic");
            return "dynamic";
        }
        const c = Qt.color(v);
        return "#" + [c.r, c.g, c.b].map((x) => Math.round(x * 255).toString(16).padStart(2, "0")).join("");
    }
    // The selection box shows the screenshot's corners (false: borderRadius)
    readonly property bool cornersMatchSelection: _bool("cornersMatchSelection", true)
    // Limits for the matched box, in pixels. Min: anything but a number
    // ("borderRadius", the default) = borderRadius. Max: 0 = no limit
    readonly property real cornersSelectionMin: {
        const v = parseFloat(_get("cornersSelectionMin", "borderRadius"));
        return v >= 0 ? v : borderRadius;
    }
    readonly property real cornersSelectionMax: {
        const v = parseFloat(_get("cornersSelectionMax", 0));
        return v > 0 ? v : Infinity;
    }
    readonly property var cornersAppliesTo: [].concat(source.cornersAppliesTo !== undefined ? source.cornersAppliesTo : ["all"]).map((x) => String(x).trim().toLowerCase())
    // [qr] enabled: look for QR codes in region and window shots
    readonly property bool qrEnabled: _bool("qrEnabled", true)
    readonly property bool saveRandomName: _bool("saveRandomName", false)
    // [search] engines: list of engine ids (see searchEngineList in shell.qml),
    // or one string separated by commas. Normalised in shell.qml.
    // [gui] hide: list of GUI items to remove (see hideableItems in shell.qml)
    // [upload] section; see config.toml. Empty url = Litterbox.
    readonly property bool uploadEnabled: _bool("uploadEnabled", false)
    readonly property string uploadExpiry: String(_get("uploadExpiry", "24h"))
    readonly property string uploadUrl: source.uploadUrl || ""
    readonly property string uploadFileField: source.uploadFileField || ""
    readonly property var uploadFields: Array.isArray(source.uploadFields) ? source.uploadFields.map(String) : []
    readonly property var uploadHeaders: Array.isArray(source.uploadHeaders) ? source.uploadHeaders.map(String) : []
    readonly property string uploadResponse: source.uploadResponse || ""
    readonly property string uploadTimeout: source.uploadTimeout !== undefined ? String(source.uploadTimeout) : ""
    // [translate] section; see config.toml. Normalised in shell.qml.
    readonly property bool translateEnabled: _bool("translateEnabled", false)
    readonly property string translateSite: String(_get("translateSite", "google"))
    readonly property string translateLanguage: String(_get("translateLanguage", "en"))
    readonly property string guiBarPosition: {
        const v = String(_get("guiBarPosition", "bottom")).trim().toLowerCase();
        return ["top", "bottom", "left", "right"].indexOf(v) >= 0 ? v : "bottom";
    }
    readonly property var guiHide: source.guiHide !== undefined ? source.guiHide : []
    readonly property var searchEngines: source.searchEngines !== undefined ? source.searchEngines : ["google"]
    readonly property bool saveOptimise: _bool("saveOptimise", true)
    // [upscale] section; see config.toml. mode is normalised in shell.qml.
    readonly property string upscaleMode: String(_get("upscaleMode", "off"))
    readonly property int upscaleMinEdge: Number(_get("upscaleMinEdge", 800)) || 800
    readonly property int upscaleScale: Number(_get("upscaleScale", 2)) || 2
    readonly property string upscaleModel: source.upscaleModel || ""
    readonly property string upscaleModels: source.upscaleModels || ""
    readonly property string upscaleBin: source.upscaleBin || ""

    function parseTOML(text) {
        let result = {
        };
        let section = "";
        const lines = text.split(/\r?\n/);
        for (let i = 0; i < lines.length; i++) {
            let line = lines[i].trim();
            if (!line || line.startsWith("#"))
                continue;

            const secMatch = line.match(/^\[(\w+)\]$/);
            if (secMatch) {
                section = secMatch[1];
                continue;
            }
            // Arrays of strings: key = ["a", "b"], also spread over lines
            // (as Home Manager may write them). Items are strings only.
            const arrayMatch = line.match(/^(\w+)\s*=\s*\[(.*)$/);
            if (arrayMatch) {
                let body = arrayMatch[2];
                while (body.replace(/"[^"]*"|'[^']*'/g, "").indexOf("]") === -1 && i + 1 < lines.length)
                    body += "\n" + lines[++i];
                body = body.replace(/("[^"]*"|'[^']*')|#[^\n]*/g, (m, str) => str || "");
                const items = [];
                const re = /"([^"]*)"|'([^']*)'/g;
                let m;
                while ((m = re.exec(body)) !== null)
                    items.push(m[1] !== undefined ? m[1] : m[2]);
                const rawKey = arrayMatch[1];
                const key = section ? section + rawKey.charAt(0).toUpperCase() + rawKey.slice(1) : rawKey;
                result[key] = items;
                continue;
            }
            const quotedMatch = line.match(/^(\w+)\s*=\s*"([^"]*)"/);
            if (quotedMatch) {
                const rawKey = quotedMatch[1];
                const key = section ? section + rawKey.charAt(0).toUpperCase() + rawKey.slice(1) : rawKey;
                result[key] = quotedMatch[2];
                continue;
            }
            const unquotedMatch = line.match(/^(\w+)\s*=\s*([^\s#]+)/);
            if (unquotedMatch) {
                const rawKey = unquotedMatch[1];
                const key = section ? section + rawKey.charAt(0).toUpperCase() + rawKey.slice(1) : rawKey;
                let val = unquotedMatch[2];
                if (val === "true") {
                    val = true;
                } else if (val === "false") {
                    val = false;
                } else {
                    const num = parseFloat(val);
                    if (!isNaN(num))
                        val = num;

                }
                result[key] = val;
                continue;
            }
        }
        return result;
    }

    function _read(file) {
        return root.parseTOML((typeof file.text === 'function') ? file.text() : file.text);
    }

    FileView {
        id: defaultFile

        path: root.defaultPath
        onLoaded: root.defaultsLoaded = true
        onLoadFailed: root.defaultsLoaded = true
        onTextChanged: {
            try {
                root.defaults = root._read(defaultFile);
            } catch (e) {
                console.warn("Failed to parse", path, e);
            }
        }
    }

    FileView {
        id: userFile

        path: root.userPath
        // Most people have no user file; that is fine.
        printErrors: false
        onLoaded: root.userLoaded = true
        onLoadFailed: root.userLoaded = true
        onTextChanged: {
            try {
                root.user = root._read(userFile);
                console.log("Config overrides loaded from:", path);
            } catch (e) {
                console.warn("Failed to parse", path, e);
            }
        }
    }

    function _color(key) {
        return _get(key, "transparent");
    }

    // A yes/no key: true or 1, false or 0 (quoted or not); anything else
    // (or no value) gives the fallback
    function _bool(key, fallback) {
        const v = source[key];
        if (v === undefined || v === null)
            return fallback;
        const s = String(v).trim().toLowerCase();
        if (s === "true" || s === "1")
            return true;
        if (s === "false" || s === "0")
            return false;
        return fallback;
    }

    function _get(key, fallback) {
        let val = source[key];
        val = (val !== undefined && val !== null) ? val : fallback;
        // Support CSS-style rgba(r, g, b, a)
        if (typeof val === "string") {
            // Check for 8-digit hex (RRGGBBAA) - commonly used in web/CSS
            if (val.match(/^#[0-9a-fA-F]{8}$/)) {
                let r = parseInt(val.substring(1, 3), 16) / 255;
                let g = parseInt(val.substring(3, 5), 16) / 255;
                let b = parseInt(val.substring(5, 7), 16) / 255;
                let a = parseInt(val.substring(7, 9), 16) / 255;
                return Qt.rgba(r, g, b, a);
            }
            const rgbaMatch = val.match(/rgba\s*\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*([\d.]+)\s*\)/);
            if (rgbaMatch)
                return Qt.rgba(parseInt(rgbaMatch[1]) / 255, parseInt(rgbaMatch[2]) / 255, parseInt(rgbaMatch[3]) / 255, parseFloat(rgbaMatch[4]));

            const rgbMatch = val.match(/rgb\s*\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)/);
            if (rgbMatch)
                return Qt.rgba(parseInt(rgbMatch[1]) / 255, parseInt(rgbMatch[2]) / 255, parseInt(rgbMatch[3]) / 255, 1);

        }
        return val;
    }

}

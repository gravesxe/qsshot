/*
 * Copyright (c) 2026 Ronin-CK
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets
import "components"

Scope {
    id: root

    property var hyprlandMonitor: Hyprland.focusedMonitor
    property string activeScreenName: hyprlandMonitor ? hyprlandMonitor.name : (Quickshell.screens.length > 0 ? Quickshell.screens[0].name : "")
    property string mode: ["region", "window"].indexOf(Quickshell.env("HQF_MODE")) !== -1 ? Quickshell.env("HQF_MODE") : "region"
    // HQF_MODE=screen|allCombined|allSeparate captures straight away, with no
    // click needed. Any actions from HQF_ACTION still apply. The overlay opens
    // in region mode underneath, which is never seen.
    readonly property string instantCapture: ["screen", "allCombined", "allSeparate"].indexOf(Quickshell.env("HQF_MODE")) !== -1 ? Quickshell.env("HQF_MODE") : ""
    property bool instantFired: false
    // GUI items [gui] hide can remove (with their keys). Region, Window, Edit
    // and Temp always stay. Command-line flags still work for hidden ones.
    readonly property var hideableItems: ["lens", "share", "upload", "ocr", "translate", "screen", "all", "all-separate", "name", "type", "clipboard", "metadata", "upscale", "cursor", "ratio"]
    readonly property var hiddenItems: {
        const v = theme.guiHide;
        const want = (Array.isArray(v) ? v.map(String) : String(v || "").split(/[\s,+]+/)).map((e) => e.trim().toLowerCase()).filter((e) => e.length > 0);
        for (const e of want) {
            if (hideableItems.indexOf(e) === -1)
                console.warn("HyprQuickFrame: [gui] hide: can't hide", e);
        }
        return want.filter((e) => hideableItems.indexOf(e) !== -1);
    }
    function shown(id) {
        return hiddenItems.indexOf(id) === -1;
    }
    readonly property var modes: ["lens", "edit", "region", "window", "temp", "share", "upload", "ocr", "translate"].filter((m) => shown(m))
    // One-shot capture buttons shown in the ControlBar (after "window").
    readonly property var actions: [["screen", "screen"], ["allCombined", "all"], ["allSeparate", "all-separate"]].filter((a) => shown(a[1])).map((a) => a[0])
    // HQF_ACTION accepts one action or several separated by commas, "+" or
    // spaces, e.g. HQF_ACTION=edit,temp or HQF_ACTION="edit temp share".
    readonly property var envActions: String(Quickshell.env("HQF_ACTION") || "").toLowerCase().split(/[\s,+]+/).filter((a) => a.length > 0)
    property bool tempActive: envActions.indexOf("temp") !== -1
    property bool editActive: envActions.indexOf("edit") !== -1
    // Built-in editor (annotationTool = "builtin"): with Edit on, the picked
    // area stays up to draw on (components/EditLayer.qml). Drawing inside it
    // adds a shape, a drag outside picks a new area, Enter captures.
    // hqf-edit (scripts/edit.rs) burns the shapes in after capture and
    // upscale. Shapes belong to one area and are never kept between runs.
    readonly property bool inlineEdit: editActive && theme.annotationTool !== "satty" && theme.annotationTool !== "gradia"
    property bool editing: false
    // The area being edited: x, y, w, h in global layout coordinates, plus
    // the saveScreenshot arguments it came from (lx, ly, screen)
    property var editArea: null
    // Shapes in area coordinates ({t: "arrow", x1, y1, x2, y2, c, s, r, o}
    // or {t: "rect", x, y, w, h, c, s, r, f, b} or {t: "brush", p: [x, y,
    // ...], c, s} or {t: "line", x1, y1, x2, y2, c, s, r} or {t: "marker", x,
    // y, d, n, c, tc, size} or {t: "highlight", x, y, w, h, c} or {t:
    // "ellipse", x, y, w, h, c, s, f}; see
    // scripts/edit.rs),
    // newest on top. Undo keeps whole lists: editPast before each change,
    // editFuture the undone ones.
    property var editOps: []
    property var editPast: []
    property var editFuture: []
    // Shape picked with the Select tool (index in editOps), -1 = none
    property int editSelected: -1
    // Several shapes picked with Select (indices into editOps, two or more;
    // editSelected is -1 then): moved, recoloured and deleted together
    property var editGroup: []
    // The shape being drawn (shown on every monitor the area covers)
    property var editCurrent: null
    // Starts as [edit] tool (theme.editTool); picking one keeps it for
    // the rest of this run
    property string editTool: theme.editTool
    onEditToolChanged: {
        commitTyping();
        editSelected = -1;
        editGroup = [];
    }
    // Text being typed (Text tool): {index (-1 = new), x, y (box top-left,
    // area coordinates), text, c (colour), bc (background colour or "")}.
    // EditLayer shows a text field for it and measures it into
    // editTypingOp, the op it becomes; commitTyping stores that.
    property var editTyping: null
    property var editTypingOp: null
    // How new shapes look: [edit] in config.toml, changed by the pills under
    // the editor's toolbar for the rest of this run (chosenEditStyle holds
    // what was picked; never saved). colour is "#rrggbbaa".
    property var chosenEditStyle: ({})
    readonly property var editStyle: ({
        "colour": chosenEditStyle.colour ?? colourHex(theme.editColor),
        "arrowRound": chosenEditStyle.arrowRound ?? theme.editRoundShapes.indexOf("arrow") !== -1,
        "arrowOpen": chosenEditStyle.arrowOpen ?? theme.editArrowHead === "open",
        "lineRound": chosenEditStyle.lineRound ?? theme.editRoundShapes.indexOf("line") !== -1,
        "boxRound": chosenEditStyle.boxRound ?? theme.editRoundShapes.indexOf("box") !== -1,
        "boxStyle": chosenEditStyle.boxStyle ?? theme.editBox,
        "textFill": chosenEditStyle.textFill ?? theme.editTextBackground,
        "highlightLine": chosenEditStyle.highlightLine ?? theme.editHighlight === "line",
        "circleFill": chosenEditStyle.circleFill ?? theme.editCircle === "fill"
    })
    // The colour panel under the editor's toolbar is open
    property bool editColourOpen: false
    // Edit turned off, or another mode picked, while editing: drop the area
    onEditActiveChanged: {
        if (!editActive && editing)
            leaveEdit(false);
    }
    onModeChanged: {
        if (editing)
            leaveEdit(false);
    }
    // Set by finishEdit for the one saveScreenshot call that captures
    property bool editConfirmed: false
    property bool shareActive: envActions.indexOf("share") !== -1
    property bool lensActive: envActions.indexOf("lens") !== -1
    // Translate needs OCR's text, so it turns OCR on (also when it is on
    // from the start); turning OCR off turns Translate off.
    property bool ocrActive: envActions.indexOf("ocr") !== -1 || envActions.indexOf("translate") !== -1 || theme.translateEnabled
    // Open the OCR text in a translation site ([translate] in config.toml).
    property bool translateActive: envActions.indexOf("translate") !== -1 || theme.translateEnabled
    onTranslateActiveChanged: {
        if (translateActive && !ocrActive)
            ocrActive = true;
    }
    // OCR puts its text on the clipboard (Text); you can still pick Image,
    // Path or Link after, and the text is then only in the notification.
    onOcrActiveChanged: {
        if (!ocrActive && translateActive)
            translateActive = false;
        if (ocrActive)
            chosenClipboard = "text";
        else if (chosenClipboard === "text")
            chosenClipboard = "";
    }
    // [translate] site and language (config only), checked here so the
    // pipeline only ever sees known values
    readonly property var translateSites: ({
        "google": "Google Translate",
        "bing": "Bing Translator",
        "deepl": "DeepL"
    })
    readonly property string translateSite: {
        const s = String(theme.translateSite || "").trim().toLowerCase();
        if (translateSites[s] !== undefined)
            return s;

        if (s !== "")
            console.warn("HyprQuickFrame: unknown translate site", theme.translateSite, "- using google");
        return "google";
    }
    readonly property string translateLanguage: {
        const l = String(theme.translateLanguage || "").trim();
        if (/^[A-Za-z]{2,3}([-_][A-Za-z0-9]{2,8})?$/.test(l))
            return l;

        if (l !== "")
            console.warn("HyprQuickFrame: bad translate language", theme.translateLanguage, "- using en");
        return "en";
    }
    // Upload to a temporary public host ([upload] in config.toml; Litterbox
    // by default). Off unless HQF_ACTION has "upload" or [upload] enabled.
    property bool uploadActive: envActions.indexOf("upload") !== -1 || theme.uploadEnabled
    // Aspect ratio for region drags: "free" or "W:H". Default: HQF_RATIO
    // (--ratio) > [region] ratio. The Ratio button (or shift + R) picks one
    // for this screenshot only. Any W:H works from config; the picker
    // holds the common ones.
    readonly property var ratioPresets: ["free", "1:1", "4:3", "3:2", "16:9", "21:9", "3:4", "2:3", "9:16", "4:5"]
    readonly property int ratioColumns: 5
    readonly property string configuredRatio: normaliseRatio(Quickshell.env("HQF_RATIO") || theme.regionRatio)
    property string chosenRatio: ""
    readonly property string regionRatio: chosenRatio || configuredRatio
    // [width, height] in lowest terms, or [0, 0] for free
    readonly property var ratioParts: {
        if (regionRatio === "free")
            return [0, 0];

        let w = Number(regionRatio.split(":")[0]), h = Number(regionRatio.split(":")[1]);
        if (Number.isInteger(w) && Number.isInteger(h)) {
            const gcd = (a, b) => b ? gcd(b, a % b) : a;
            const g = gcd(w, h);
            w /= g;
            h /= g;
        }
        return [w, h];
    }
    property bool ratioPicking: false
    property int ratioIndex: 0
    // How long the link lives: HQF_EXPIRY (--expiry) > [upload] expiry (24h).
    // The Keep button (shown while Upload is on) cycles it for this screenshot.
    readonly property var expiryChoices: ["1h", "12h", "24h", "72h"]
    readonly property string configuredExpiry: normaliseExpiry(Quickshell.env("HQF_EXPIRY") || theme.uploadExpiry)
    property string chosenExpiry: ""
    readonly property string uploadExpiry: chosenExpiry || configuredExpiry
    // File type: an ImageMagick coder name (PNG, JPEG, WEBP, ...) or ASK.
    // Default for every run: HQF_FORMAT (--format) > [save] format in
    // config.toml (JPEG if unset). Nothing is remembered between runs.
    readonly property string configuredFormat: normaliseFormat(Quickshell.env("HQF_FORMAT") || theme.saveFormat)
    readonly property bool askFormat: configuredFormat === "ASK"
    // Picked for this screenshot (button above the bar, or F). Each run is
    // one screenshot, so the next run starts from the default again.
    property string chosenFormat: ""
    readonly property string saveFormat: chosenFormat || (askFormat ? "JPEG" : configuredFormat)
    // What goes on the clipboard: "image" (default), "path" (the file's path
    // as text), "link" (the upload's link; only with Upload on), "text"
    // (OCR's text; only with OCR on) or "none" (save only). Default:
    // HQF_CLIPBOARD (--clipboard) > [save] clipboard.
    // The Clipboard button (or C) cycles it for this screenshot only.
    // Turning Upload on switches it to "link", OCR to "text" (OCR wins when
    // both are on from the start). "none" is not allowed with
    // Temp (nothing would be kept at all) or Lens (image search pastes the
    // image): turning either on switches it to "image".
    readonly property string configuredClipboard: normaliseClipboard(Quickshell.env("HQF_CLIPBOARD") || theme.saveClipboard)
    property string chosenClipboard: ""
    readonly property string clipboardMode: {
        // OCR defaults to Text, Upload to Link, also when on from the start
        let m = chosenClipboard || (ocrActive ? "text" : uploadActive ? "link" : configuredClipboard);
        if ((m === "link" && !uploadActive) || (m === "text" && !ocrActive))
            m = configuredClipboard;
        return m === "none" && (tempActive || lensActive) ? "image" : m;
    }
    // Strip metadata (EXIF, XMP, comments, dates) from what is saved, copied,
    // shared and pasted into image search. Default: HQF_METADATA (--metadata) > [save]
    // stripMetadata (true). The Metadata button (or M) flips it for this
    // screenshot only.
    readonly property bool configuredStrip: {
        const e = String(Quickshell.env("HQF_METADATA") || "").trim().toLowerCase();
        return e === "strip" ? true : e === "keep" ? false : theme.saveStripMetadata;
    }
    property string chosenStrip: ""
    readonly property bool stripMetadata: chosenStrip ? chosenStrip === "strip" : configuredStrip
    // Mouse cursor in the screenshot. Default: HQF_CURSOR (--cursor) >
    // cursor in config.toml (false). The Cursor button (or P) flips it for
    // this screenshot only.
    readonly property bool configuredCursor: {
        const e = String(Quickshell.env("HQF_CURSOR") || "").trim().toLowerCase();
        return e === "show" ? true : e === "hide" ? false : theme.cursor;
    }
    property string chosenCursor: ""
    // Gradient in the region size label: HQF_SIZE_GRADIENT (--size-gradient
    // on|off) > [region] sizeGradient
    readonly property bool sizeGradient: {
        const e = String(Quickshell.env("HQF_SIZE_GRADIENT") || "").trim().toLowerCase();
        return e === "on" ? true : e === "off" ? false : theme.regionSizeGradient;
    }
    // Band speed: HQF_SIZE_GRADIENT_SPEED (--size-gradient-speed) >
    // [region] sizeGradientSpeed; 1 = one cycle every 2.4 s
    readonly property real sizeGradientSpeed: {
        const e = Number(Quickshell.env("HQF_SIZE_GRADIENT_SPEED") || "");
        return e > 0 ? e : theme.regionSizeGradientSpeed;
    }
    // Where the bar sits: HQF_BAR (--bar) > [gui] barPosition (bottom)
    readonly property string barPosition: {
        const e = String(Quickshell.env("HQF_BAR") || "").trim().toLowerCase();
        return ["top", "bottom", "left", "right"].indexOf(e) >= 0 ? e : theme.guiBarPosition;
    }
    readonly property bool barVertical: barPosition === "left" || barPosition === "right"
    // Side a hover tip opens on: towards the middle of the screen
    readonly property string tipSide: ({ "bottom": "above", "top": "below", "left": "right", "right": "left" })[barPosition]
    readonly property bool showCursor: chosenCursor ? chosenCursor === "show" : configuredCursor
    // Random file name (saved file, the file on the clipboard, a kept path)
    // instead of screenshot-<date>. Default: HQF_NAME (--name) > [save]
    // randomName (false). The Name button (or N) flips it for this
    // screenshot only.
    readonly property bool configuredRandomName: {
        const e = String(Quickshell.env("HQF_NAME") || "").trim().toLowerCase();
        return e === "random" ? true : e === "date" ? false : theme.saveRandomName;
    }
    property string chosenName: ""
    readonly property bool randomName: chosenName ? chosenName === "random" : configuredRandomName
    // AI upscale with upscayl-bin: "off", "auto" (short side under
    // [upscale] minEdge) or "always". Default: HQF_UPSCALE (--upscale) >
    // [upscale] mode. The Upscale button (or X) cycles it for this
    // screenshot only.
    readonly property var upscaleChoices: ["off", "auto", "always"]
    readonly property string configuredUpscale: {
        for (const v of [Quickshell.env("HQF_UPSCALE"), theme.upscaleMode]) {
            const e = String(v || "").trim().toLowerCase();
            if (upscaleChoices.indexOf(e) !== -1)
                return e;
        }
        return "off";
    }
    property string chosenUpscale: ""
    readonly property string upscaleMode: chosenUpscale || configuredUpscale
    readonly property bool copyPath: clipboardMode === "path"
    readonly property bool copyNone: clipboardMode === "none"
    readonly property bool copyLink: clipboardMode === "link"
    readonly property bool copyText: clipboardMode === "text"
    // Upload puts its link on the clipboard (Link); you can still pick
    // Image or Path after. Turning Upload off drops Link again.
    onUploadActiveChanged: {
        if (uploadActive)
            chosenClipboard = "link";
        else if (chosenClipboard === "link")
            chosenClipboard = "";
    }
    onTempActiveChanged: {
        if (tempActive && (chosenClipboard || configuredClipboard) === "none")
            chosenClipboard = "image";
    }
    // Image search needs the image on the clipboard, so None is out too
    onLensActiveChanged: {
        if (lensActive && (chosenClipboard || configuredClipboard) === "none")
            chosenClipboard = "image";
    }
    // Image search engines (the Lens action). Each opens its own page in the
    // browser, where you paste the screenshot (Ctrl+V): pasting uses the
    // browser's own session, which uploading from here can't (see lensFn).
    // note: what to do on that page, shown in the picker.
    // byUrl: with Upload on, search by the uploaded link instead ({url} is
    // the link, percent-encoded); no paste needed. Checked in a browser
    // (2026-12): Google Lens, Yandex, Bing, TinEye and Sogou take a link;
    // Lenso, Baidu and Shutterstock have no working link search.
    readonly property var searchEngineList: [
        { "id": "google", "name": "Google Lens", "url": "https://lens.google.com/", "note": "Ctrl+V", "byUrl": "https://lens.google.com/uploadbyurl?url={url}" },
        { "id": "yandex", "name": "Yandex", "url": "https://yandex.com/images/", "note": "Ctrl+V", "byUrl": "https://yandex.com/images/search?rpt=imageview&url={url}" },
        { "id": "bing", "name": "Bing Visual Search", "url": "https://www.bing.com/visualsearch", "note": "Ctrl+V", "byUrl": "https://www.bing.com/images/search?view=detailv2&iss=sbi&form=SBIVSP&sbisrc=UrlPaste&q=imgurl:{url}" },
        { "id": "tineye", "name": "TinEye", "url": "https://tineye.com/", "note": "Ctrl+V", "byUrl": "https://tineye.com/search?url={url}" },
        { "id": "lenso", "name": "Lenso.ai", "url": "https://lenso.ai/", "note": "Ctrl+V" },
        { "id": "baidu", "name": "Baidu", "url": "https://graph.baidu.com/pcpage/index?tpl_from=pc", "note": "Ctrl+V" },
        { "id": "sogou", "name": "Sogou", "url": "https://pic.sogou.com/", "note": "camera icon, then Ctrl+V", "byUrl": "https://pic.sogou.com/ris?query={url}" },
        { "id": "shutterstock", "name": "Shutterstock", "url": "https://www.shutterstock.com/", "note": "Search by image, then Ctrl+V" }
    ]
    // Default: HQF_ENGINES (--engines) > [search] engines (["google"]).
    readonly property var configuredEngines: normaliseEngines(Quickshell.env("HQF_ENGINES") || theme.searchEngines)
    // Picked for this screenshot in the engine picker (null = default)
    property var chosenEngines: null
    readonly property var searchEngines: chosenEngines || configuredEngines
    // Engine picker: open, its highlighted row (0 = All), and the ticks so far
    property bool enginePicking: false
    property int engineIndex: 0
    property var enginePending: []
    // The picker's grid: the most common still-image formats. Anything else
    // ImageMagick writes still works from config.toml or --format.
    readonly property var pickerFormats: ["JPEG", "PNG", "WEBP", "AVIF", "JXL", "HEIC", "GIF", "BMP", "TIFF", "QOI", "JP2", "TGA", "ICO", "PSD", "EXR", "HDR", "DDS", "PPM", "PCX", "XPM"]
    readonly property int pickerColumns: 5
    // Formats the local ImageMagick can write (filled by formatProbe).
    // Empty = unknown, so the picker allows all.
    property var writableFormats: []
    // The picker is open: from the Type button, or before a capture
    // with format = "ask" (then pendingCapture holds { images, dir }).
    property bool formatPicking: false
    // Any picker is open (file type or search engines): other keys and the
    // selection are paused meanwhile
    readonly property bool picking: formatPicking || enginePicking || ratioPicking
    property var pendingCapture: null
    property int pickerIndex: 0
    property int connectivityStatus: 0
    property string lastSavedPath: ""
    // lastSavedPath without its extension: if the format can't be written,
    // the pipeline saves "<base>.png" instead.
    property string lastSavedBase: ""
    property string lastTimestamp: ""
    property var theme: themeObj
    property bool capturing: false
    property bool overlaysVisible: true
    // Stills for freeze, grabbed with grim before the overlay appears
    // (stillCmd): c-<output>.ppm has the cursor as it really was (shape and
    // spot), n-<output>.ppm has none, patch.ppm is the box around the
    // cursor from the c- moment. The overlay shows n-; Show adds the patch
    // if the content under the box is still (patchRect set), so Show and
    // Hide differ only in the cursor. Over moving content (video) a box from
    // an older frame would show as a square, so Show uses c- instead. The
    // shot is cut from the same files: what you see is what is captured.
    // Until they exist the overlays stay unmapped. stillDir "" after
    // stillsDone = the grab failed: the overlays fall back to a
    // ScreencopyView.
    property string stillDir: ""
    // [x, y, width, height] of patch.ppm in layout coordinates, or null
    // (no box, or moving content: Show then uses the c- stills)
    property var patchRect: null
    property bool stillsDone: false
    // The grab can take ~2 s over moving content: the watchdog (no still
    // shown in time = quit) only starts once it is done
    onStillsDoneChanged: {
        if (stillsDone)
            readyWatchdog.start();
    }

    function shellEscape(s) {
        return "'" + s.replace(/'/g, "'\\''") + "'";
    }

    function normaliseClipboard(c) {
        const s = String(c || "").trim().toLowerCase();
        if (s === "image" || s === "path" || s === "none")
            return s;

        if (s !== "")
            console.warn("HyprQuickFrame: unknown clipboard setting", c, "- using image");
        return "image";
    }

    // Engine ids from a list or a "a, b c" string: known ones only, in the
    // order of searchEngineList, at least one (Google Lens).
    function normaliseEngines(v) {
        const want = (Array.isArray(v) ? v.map(String) : String(v || "").split(/[\s,+]+/)).map((e) => e.trim().toLowerCase()).filter((e) => e.length > 0);
        const ids = searchEngineList.map((e) => e.id);
        for (const e of want) {
            if (e !== "all" && ids.indexOf(e) === -1)
                console.warn("HyprQuickFrame: unknown search engine", e);
        }
        const out = want.indexOf("all") !== -1 ? ids : ids.filter((id) => want.indexOf(id) !== -1);
        return out.length > 0 ? out : ["google"];
    }

    function engineById(id) {
        for (const e of searchEngineList) {
            if (e.id === id)
                return e;
        }
        return null;
    }

    // Short label for the Search button: "Google Lens", "Yandex +2", "All"
    function enginesLabel() {
        const list = searchEngines;
        if (list.length === searchEngineList.length && list.length > 1)
            return "All";
        const first = engineById(list[0]);
        return (first ? first.name : list[0]) + (list.length > 1 ? " +" + (list.length - 1) : "");
    }

    function openEngines() {
        enginePending = searchEngines.slice();
        engineIndex = 0;
        enginePicking = true;
    }

    // Row 0 is "All": ticks every engine, or (when all are ticked) goes back
    // to just Google Lens. At least one engine always stays ticked.
    function toggleEngine(row) {
        if (!enginePicking)
            return ;

        const ids = searchEngineList.map((e) => e.id);
        let next;
        if (row === 0) {
            next = enginePending.length === ids.length ? ["google"] : ids.slice();
        } else {
            const id = ids[row - 1];
            const on = enginePending.indexOf(id) !== -1;
            if (on && enginePending.length === 1)
                return ;

            next = ids.filter((x) => x === id ? !on : enginePending.indexOf(x) !== -1);
        }
        enginePending = next;
    }

    function engineMove(step) {
        const n = searchEngineList.length + 1;
        engineIndex = (engineIndex + step + n) % n;
    }

    // Enter / Done: use the ticked engines for this screenshot, Lens on
    function confirmEngines() {
        if (!enginePicking)
            return ;

        chosenEngines = enginePending.slice();
        enginePicking = false;
        lensActive = true;
    }

    function cancelEngines() {
        enginePicking = false;
    }

    function toggleName() {
        chosenName = randomName ? "date" : "random";
    }

    // 5 to 10 random letters and digits. Not secret, just not the date, so
    // Math.random is enough. A clash would only overwrite in
    // ~/Pictures/Screenshots: 36^5 = 60 million names at the shortest.
    function makeRandomName() {
        const c = "abcdefghijklmnopqrstuvwxyz0123456789";
        const n = 5 + Math.floor(Math.random() * 6);
        let s = "";
        for (let i = 0; i < n; i++)
            s += c[Math.floor(Math.random() * c.length)];
        return s;
    }

    function normaliseExpiry(e) {
        const s = String(e || "").trim().toLowerCase();
        if (expiryChoices.indexOf(s) !== -1)
            return s;

        if (s !== "")
            console.warn("HyprQuickFrame: unknown upload expiry", e, "- using 24h");
        return "24h";
    }

    // "16:9", "16x9", "16/9" -> "16:9"; "free", "" or anything else -> "free"
    function normaliseRatio(r) {
        const s = String(r || "").trim().toLowerCase();
        const m = s.match(/^(\d+(?:\.\d+)?)\s*[:x\/]\s*(\d+(?:\.\d+)?)$/);
        if (m && Number(m[1]) > 0 && Number(m[2]) > 0)
            return Number(m[1]) + ":" + Number(m[2]);

        if (s !== "" && s !== "free")
            console.warn("HyprQuickFrame: unknown ratio", r, "- using free");
        return "free";
    }

    // Ratio picker (Ratio button or shift + R). Picking one switches to Region.
    function openRatios() {
        const i = ratioPresets.indexOf(regionRatio);
        ratioIndex = i === -1 ? 0 : i;
        formatPicking = false;
        enginePicking = false;
        ratioPicking = true;
    }

    function ratioMove(step) {
        ratioIndex = (ratioIndex + step + ratioPresets.length) % ratioPresets.length;
    }

    function pickRatio(i) {
        if (!ratioPicking || i < 0 || i >= ratioPresets.length)
            return ;

        chosenRatio = ratioPresets[i];
        ratioPicking = false;
        mode = "region";
    }

    function cycleExpiry() {
        chosenExpiry = expiryChoices[(expiryChoices.indexOf(uploadExpiry) + 1) % expiryChoices.length];
    }

    function cycleUpscale() {
        chosenUpscale = upscaleChoices[(upscaleChoices.indexOf(upscaleMode) + 1) % upscaleChoices.length];
    }

    function toggleStrip() {
        chosenStrip = stripMetadata ? "keep" : "strip";
    }

    function toggleCursor() {
        chosenCursor = showCursor ? "hide" : "show";
    }

    // Image -> Path -> Link -> Text -> None -> Image. Link only while Upload
    // is on, Text only while OCR is on; None is skipped while Temp or Lens is on.
    function cycleClipboard() {
        const order = ["image", "path"].concat(uploadActive ? ["link"] : []).concat(ocrActive ? ["text"] : []).concat(tempActive || lensActive ? [] : ["none"]);
        chosenClipboard = order[(order.indexOf(clipboardMode) + 1) % order.length];
    }

    // "jpg" -> "JPEG", ".webp" -> "WEBP", "ask" -> "ASK". Empty, or anything
    // that is not a plain coder name, falls back to JPEG.
    function normaliseFormat(f) {
        let s = String(f || "").trim().replace(/^\./, "").toUpperCase();
        if (s === "")
            return "JPEG";

        if (s === "JPG")
            return "JPEG";

        if (s === "TIF")
            return "TIFF";

        if (!/^[A-Z0-9]+$/.test(s)) {
            console.warn("HyprQuickFrame: unknown save format", f, "- using JPEG");
            return "JPEG";
        }
        return s;
    }

    // File extension for a coder name.
    function formatExt(f) {
        return f === "JPEG" ? "jpg" : f.toLowerCase();
    }

    // MIME type offered on the clipboard for a coder name.
    function formatMime(f) {
        const known = {
            "JPEG": "image/jpeg",
            "PNG": "image/png",
            "WEBP": "image/webp",
            "AVIF": "image/avif",
            "JXL": "image/jxl",
            "HEIC": "image/heic",
            "GIF": "image/gif",
            "BMP": "image/bmp",
            "TIFF": "image/tiff",
            "QOI": "image/qoi",
            "JP2": "image/jp2",
            "TGA": "image/x-tga",
            "ICO": "image/vnd.microsoft.icon",
            "PSD": "image/vnd.adobe.photoshop",
            "EXR": "image/x-exr",
            "HDR": "image/vnd.radiance",
            "DDS": "image/vnd-ms.dds",
            "PPM": "image/x-portable-pixmap",
            "PCX": "image/vnd.zbrush.pcx",
            "XPM": "image/x-xpixmap"
        };
        return known[f] || ("image/x-" + f.toLowerCase());
    }

    function pickerCanWrite(i) {
        return i >= 0 && i < pickerFormats.length && (writableFormats.length === 0 || writableFormats.indexOf(pickerFormats[i]) !== -1);
    }

    // Move the picker highlight, skipping formats that can't be written.
    function pickerMove(step) {
        let i = pickerIndex;
        for (let n = 0; n < pickerFormats.length; n++) {
            i = (i + step + pickerFormats.length) % pickerFormats.length;
            if (pickerCanWrite(i)) {
                pickerIndex = i;
                return ;
            }
        }
    }

    // Open the picker on the current format. With images/dir it runs that
    // capture once a format is chosen (format = "ask").
    function openPicker(images, dir) {
        const cur = pickerFormats.indexOf(saveFormat);
        pickerIndex = pickerCanWrite(cur) ? cur : 0;
        if (!pickerCanWrite(pickerIndex))
            pickerMove(1);

        pendingCapture = images ? {
            "images": images,
            "dir": dir
        } : null;
        enginePicking = false;
        formatPicking = true;
    }

    function pickFormat(i) {
        if (!formatPicking || !pickerCanWrite(i))
            return ;

        const p = pendingCapture;
        chosenFormat = pickerFormats[i];
        pendingCapture = null;
        formatPicking = false;
        if (p)
            startCapture(p.images, p.dir);

    }

    // Escape in the picker: close it, back to selecting. An instant capture
    // (--screen, --all, ...) waiting on it has nothing to go back to: quit.
    function cancelPick() {
        const waiting = pendingCapture !== null;
        pendingCapture = null;
        formatPicking = false;
        // Picker cancelled after Done: back to the area and its shapes
        if (waiting && root.editConfirmed) {
            root.editConfirmed = false;
            root.editing = true;
            return ;
        }
        if (waiting && instantCapture !== "")
            Qt.quit();

    }

    // Every capture source ends here. images: [{ grim, base, focused }], base
    // being the target path in ~/Pictures/Screenshots without an extension.
    // With format = "ask" the picker opens first (Temp too: the clipboard
    // gets the chosen format).
    function startCapture(images, dir) {
        if (askFormat && !chosenFormat) {
            openPicker(images, dir);
            return ;
        }
        const ext = formatExt(saveFormat);
        for (let i = 0; i < images.length; i++) {
            // Random name: same folder, the name part replaced (once: the
            // picker calls this again after a pick)
            if (randomName && !images[i].randomised) {
                images[i].base = images[i].base.replace(/[^/]*$/, makeRandomName());
                images[i].randomised = true;
            }
        }
        let focusedBase = images[0].base;
        for (let i = 0; i < images.length; i++) {
            images[i].dest = images[i].base + "." + ext;
            if (images[i].focused)
                focusedBase = images[i].base;

        }
        lastSavedBase = tempActive ? "" : focusedBase;
        lastSavedPath = tempActive ? "" : focusedBase + "." + ext;
        runCapture(buildPipeline(images, dir));
    }

    function allScreensRect() {
        const screens = Quickshell.screens;
        let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
        for (let i = 0; i < screens.length; i++) {
            const s = screens[i];
            minX = Math.min(minX, s.x);
            minY = Math.min(minY, s.y);
            maxX = Math.max(maxX, s.x + s.width);
            maxY = Math.max(maxY, s.y + s.height);
        }
        return { x: minX, y: minY, width: maxX - minX, height: maxY - minY };
    }

    // Monitor-local x/y to global layout coordinates. "*": already global
    // (e.g. a selection spanning several monitors).
    function toGlobal(x, y, screenName) {
        if (screenName === "*")
            return { x: x, y: y };

        let target = null;
        for (const m of Hyprland.monitors.values) {
            if (m.name === screenName) { target = m; break; }
        }
        if (!target) target = hyprlandMonitor;
        return { x: x + target.lastIpcObject.x, y: y + target.lastIpcObject.y };
    }

    function grimGeometry(x, y, width, height, screenName) {
        const g = toGlobal(x, y, screenName);
        return `${Math.round(g.x)},${Math.round(g.y)} ${Math.round(width)}x${Math.round(height)}`;
    }

    function runPostSaveHook() {
        const hook = theme.postSaveHook;
        if (!hook || !root.lastSavedPath)
            return ;

        const filePath = root.lastSavedPath;
        const fileName = filePath.substring(filePath.lastIndexOf('/') + 1);
        const dirPath = filePath.substring(0, filePath.lastIndexOf('/'));
        let cmd = hook;
        cmd = cmd.replace(/%f/g, shellEscape(filePath));
        cmd = cmd.replace(/%n/g, shellEscape(fileName));
        cmd = cmd.replace(/%d/g, shellEscape(dirPath));
        cmd = cmd.replace(/%t/g, shellEscape(root.lastTimestamp));
        Quickshell.execDetached(["sh", "-c", cmd]);
    }

    function screenshotsDir() {
        const picturesBase = Quickshell.env("XDG_PICTURES_DIR") || (Quickshell.env("HOME") + "/Pictures");
        return picturesBase + "/Screenshots";
    }

    // gradia is launched detached (and may be a single-instance flatpak that
    // hands off to a running copy and returns at once), so nothing can wait
    // for its result. It is only used when no later step needs the edited
    // image: with temp, share, lens or ocr on, edit falls back to satty.
    function useGradia() {
        return root.editActive && theme.annotationTool === "gradia" && !root.tempActive && !root.shareActive && !root.uploadActive && !root.lensActive && !root.ocrActive;
    }

    // The one capture pipeline, used by every capture source.
    // images: [{ grim, dest, focused }]
    //   grim:    grim source arguments, already shell-escaped ("-g '...'", "-o '...'")
    //   dest:    target file in ~/Pictures/Screenshots (ignored with temp),
    //            with the extension of root.saveFormat (set by startCapture)
    //   focused: the image that goes to the clipboard, Lens and OCR
    // Steps, per produced image:
    //   1 capture  into the scratch dir as "$hqf_dir/<i>.png" (every image first: one frozen moment)
    //     upscale  upscayl-bin, in place, if [upscale] mode asks (auto: small images only)
    //   2 edit     satty, one image at a time; keeps what the user saved or copied, Escape drops the image
    //   3 copy     focused image to the clipboard, in root.saveFormat
    //   4 save     to ~/Pictures/Screenshots in root.saveFormat, unless temp
    //              (both convert with ImageMagick once, via hqf_conv)
    //   5 share    KDE Connect
    //   6 lens     focused image only
    //   7 ocr      focused image only (copies its text in Text mode)
    //   8 notify   one notification listing what actually happened
    // A step that finds no image does nothing. Steps are separate statements
    // (never chained with &&), so a failing step never skips the later ones.
    function buildPipeline(images, dir) {
        const gradia = useGradia();
        const multi = images.length > 1;
        let focus = 0;
        for (let i = 0; i < images.length; i++) {
            if (images[i].focused) {
                focus = i;
                break;
            }
        }
        const s = [root.ocrFn + root.translateFn + root.lensFn + root.uploadFn + root.cursorFns + root.pipelineFns + root.scratchDirCmd, `hqf_focus=${focus}; hqf_pics=${shellEscape(dir)}; hqf_lens_hold=${root.lensActive && (root.copyText || root.copyPath || root.copyLink) ? 1 : ""}; hqf_ocr_copy=${root.copyText ? 1 : ""}; hqf_expiry=${shellEscape(root.uploadExpiry)}`,
            `hqf_fmt=${shellEscape(root.saveFormat)}; hqf_ext=${shellEscape(formatExt(root.saveFormat))}; hqf_quality=${Math.max(0, Math.min(100, Math.round(theme.saveQuality || 0)))}; hqf_strip=${root.stripMetadata ? 1 : ""}; hqf_opt=${theme.saveOptimise ? 1 : ""}; hqf_mime=${shellEscape(formatMime(root.saveFormat))}; hqf_copy_bin=${shellEscape(root.copyLocalBin)}; hqf_edit_bin=${shellEscape(root.editLocalBin)}`];
        // With freeze the shot is cut from the stills the overlay shows (the
        // patch only when the cursor is shown). If grim has to capture the
        // screen instead, the live cursor (the + of the overlay) is hidden
        // with freeze, and without it whenever the cursor is hidden.
        const useStills = theme.freeze && root.stillDir !== "";
        const withPatch = useStills && root.showCursor && root.patchRect;
        s.push(`hqf_still=${useStills ? shellEscape(root.stillDir) : ""}; hqf_still_pre=${root.showCursor && !root.patchRect ? "c" : "n"}; hqf_mons=${shellEscape(root.monitorTable())}; hqf_patch=${withPatch ? shellEscape(root.patchRect.join(" ")) : ""}; hqf_cap_hide=${theme.freeze || !root.showCursor ? 1 : ""}`);
        for (let i = 0; i < images.length; i++)
            s.push(`hqf_capture ${i} ${images[i].grim}`);
        s.push("hqf_cursor_show");
        // Tells the overlay it may hide now (screenshotProcess stdout)
        s.push("echo hqf:captured");
        s.push(`[ "$hqf_ncap" -gt 0 ] || exit 1`);
        // Upscale first, so editing, the clipboard, saving, image search and
        // OCR all get the bigger image (and annotations aren't upscaled)
        if (root.upscaleMode !== "off") {
            const sc = [2, 3, 4].indexOf(theme.upscaleScale) !== -1 ? theme.upscaleScale : 2;
            s.push(`hqf_up_mode=${shellEscape(root.upscaleMode)}; hqf_up_min=${Math.max(1, Math.round(theme.upscaleMinEdge))}; hqf_up_scale=${sc}; hqf_up_model=${shellEscape(theme.upscaleModel)}; hqf_up_models=${shellEscape(theme.upscaleModels)}; hqf_up_bin=${shellEscape(theme.upscaleBin)}`);
            for (let i = 0; i < images.length; i++)
                s.push(`hqf_upscale ${i}`);
        }
        // Built-in editor: the shapes drawn on the overlay (one image).
        // Anything it can't take (All separate) still opens satty.
        if (root.editConfirmed && root.editArea) {
            if (root.editOps.length > 0)
                s.push(`hqf_annotate 0 ${shellEscape(writeEditJson())}`);
        } else if (root.editActive && !gradia) {
            for (let i = 0; i < images.length; i++)
                s.push(`hqf_edit ${i}`);
        }
        // gradia alone keeps its old behaviour: a single capture is not copied
        if (root.clipboardMode === "image" && (!gradia || multi))
            s.push(`hqf_copy ${focus} ${shellEscape(images[focus].dest)}`);
        // Lossless shrink, before anything keeps a file (save, path, share);
        // with Temp and only the image copied nothing is kept, so skip it
        if (theme.saveOptimise && (!root.tempActive || root.copyPath || root.shareActive || root.uploadActive)) {
            for (let i = 0; i < images.length; i++)
                s.push(`hqf_shrink_img ${i}`);
        }
        if (!root.tempActive) {
            for (let i = 0; i < images.length; i++)
                s.push(`hqf_save ${i} ${shellEscape(images[i].dest)}`);
        }
        // Path mode: after saving, so the path is the saved file (or a copy
        // kept in the temp folder with Temp). Every image's path, one per line.
        if (root.copyPath)
            s.push("hqf_copy_path " + images.map((im, i) => `${i} ${shellEscape(im.dest)}`).join(" "));
        if (root.shareActive) {
            for (let i = 0; i < images.length; i++)
                s.push(`hqf_share ${i}`);
            // A local path is no use on the phone, and with None the
            // clipboard holds something unrelated
            if (root.clipboardMode === "image")
                s.push("hqf_share_clipboard");
        }
        // Upload every image; Link mode puts the links on the clipboard (or
        // the image, if no upload worked). Before Lens, which can then
        // search by the focused image's link.
        if (root.uploadActive) {
            for (let i = 0; i < images.length; i++)
                s.push(`hqf_upload ${i} ${shellEscape(images[i].dest)}`);
            if (root.copyLink)
                s.push(`hqf_copy_link ${focus} ${shellEscape(images[focus].dest)}`);
        }
        // Per engine: page to paste in, link-search template ("" = none), name
        if (root.lensActive)
            s.push(`hqf_lens_image ${focus} ` + root.searchEngines.map((id) => {
                const e = root.engineById(id);
                return [e.url, root.uploadActive ? (e.byUrl || "") : "", e.name].map((x) => shellEscape(x)).join(" ");
            }).join(" "));
        if (root.ocrActive)
            s.push(`if hqf_has ${focus}; then hqf_ocr "$(hqf_path ${focus})"; fi`);
        // Text mode, but no text: copy the image instead, so the clipboard
        // isn't left empty (or with only Lens's one-paste offers)
        if (root.copyText)
            s.push(`if [ -z "$hqf_ocr_copied" ]; then hqf_lens_stop; hqf_copy ${focus} ${shellEscape(images[focus].dest)}; fi`);
        // After OCR: its text is on the clipboard (DeepL and long text paste it)
        if (root.ocrActive && root.translateActive)
            s.push(`if [ -n "$hqf_ocr_ok" ]; then hqf_translate "$hqf_o"; fi`);
        if (gradia) {
            // gradia edits the saved file itself; no notification (old behaviour)
            // The saved file is dest, or base.png if the type couldn't be written
            for (let i = 0; i < images.length; i++) {
                const paths = [images[i].dest, images[i].base + ".png"].map((f) => shellEscape(f));
                const open = paths.map((e) => multi ? `gradia ${e} || flatpak run be.alexandervanhee.gradia ${e}` : `hyprctl dispatch exec -- "gradia ${e} || flatpak run be.alexandervanhee.gradia ${e}"`);
                s.push(`if [ -f ${paths[0]} ]; then ${open[0]}; elif [ -f ${paths[1]} ]; then ${open[1]}; fi`);
            }
        } else {
            s.push("hqf_notify");
        }
        // Path or Link mode: Lens borrowed the clipboard for one paste per
        // engine (hqf_lens_hold): wait for them, then put the path or link
        // back. In Text mode OCR does this wait itself and copies its text.
        if (root.lensActive && (root.copyPath || root.copyLink))
            s.push("hqf_lens_restore");
        s.push("hqf_linger");
        s.push("exit 0");
        return s.join("\n");
    }

    function saveScreenshot(x, y, width, height, screenName) {
        if (root.capturing || root.picking)
            return ;

        // Built-in editor: keep the area up to draw on first
        if (root.inlineEdit && !root.editConfirmed) {
            startEditing(x, y, width, height, screenName);
            return ;
        }
        const dir = screenshotsDir();
        const timestamp = Qt.formatDateTime(new Date(), "yyyy-MM-dd_hh-mm-ss");
        root.lastTimestamp = timestamp;
        startCapture([{
            "grim": "-g " + shellEscape(grimGeometry(x, y, width, height, screenName)),
            "base": `${dir}/screenshot-${timestamp}`,
            "focused": true
        }], dir);
    }

    function startEditing(x, y, width, height, screenName) {
        const g = toGlobal(x, y, screenName);
        root.editArea = { x: g.x, y: g.y, w: width, h: height, lx: x, ly: y, screen: screenName };
        root.editOps = [];
        root.editPast = [];
        root.editFuture = [];
        root.editSelected = -1;
        root.editGroup = [];
        root.editCurrent = null;
        regionSelection.show(g.x, g.y, width, height);
        root.editing = true;
    }

    // Leave the editor; the shapes go. keepBox: a drag outside starts a new
    // box itself, so the old one must not be cleared under it.
    function leaveEdit(keepBox) {
        root.editTyping = null;
        root.editTypingOp = null;
        root.editing = false;
        root.editColourOpen = false;
        root.editOps = [];
        root.editPast = [];
        root.editFuture = [];
        root.editSelected = -1;
        root.editGroup = [];
        root.editCurrent = null;
        if (!keepBox && root.editArea)
            regionSelection.clear(root.editArea.x, root.editArea.y);
        root.editArea = null;
    }

    // A drag outside the edited area (EditLayer): past minSize it draws a
    // new box; let go and that becomes the new area (this edit is dropped).
    // Shrunk back too small, or canceled: the edit stays as it was.
    property bool editReselecting: false

    function editReselect(phase, x, y, selector) {
        const s = regionSelection, a = root.editArea;
        if (phase === "begin") {
            // Window mode picks windows, not boxes: a drag outside does nothing
            if (root.mode !== "region")
                return ;
            root.commitTyping();
            root.editColourOpen = false;
            root.editReselecting = true;
            s.begin(x, y);
        } else if (phase === "move") {
            if (root.editReselecting)
                s.update(x, y);
        } else {
            root.editReselecting = false;
            const m = Math.max(1, theme.regionMinSize);
            if (phase === "end" && root.mode === "region" && s.targetWidth >= m && s.targetHeight >= m) {
                root.leaveEdit(true);
                selector.finishDrag();
            } else if (a) {
                s.show(a.x, a.y, a.w, a.h);
            }
        }
    }

    function finishEdit() {
        const a = root.editArea;
        if (!a)
            return ;
        commitTyping();
        root.editCurrent = null;
        root.editing = false;
        root.editColourOpen = false;
        root.editConfirmed = true;
        saveScreenshot(a.lx, a.ly, a.w, a.h, a.screen);
    }

    // Call before a change that undo should take back
    function pushEditHistory() {
        root.editPast = root.editPast.concat([root.editOps]);
        root.editFuture = [];
    }

    function addEditOp(op) {
        pushEditHistory();
        root.editOps = root.editOps.concat([op]);
    }

    // Replace shape i (a move or resize in progress; the Select tool pushes
    // history once, when the drag starts to change something)
    function setEditOp(i, op) {
        const ops = root.editOps.slice();
        ops[i] = op;
        root.editOps = ops;
    }

    function deleteSelectedOp() {
        const i = root.editSelected;
        const gone = root.editGroup.length > 0 ? root.editGroup : [i];
        if (gone.length === 1 && (i < 0 || i >= root.editOps.length))
            return ;
        pushEditHistory();
        root.editOps = root.editOps.filter((_, k) => gone.indexOf(k) === -1);
        root.editSelected = -1;
        root.editGroup = [];
    }

    function undoEdit() {
        if (root.editPast.length === 0)
            return ;
        root.editFuture = root.editFuture.concat([root.editOps]);
        root.editOps = root.editPast[root.editPast.length - 1];
        root.editPast = root.editPast.slice(0, -1);
        root.editSelected = -1;
        root.editGroup = [];
    }

    function redoEdit() {
        if (root.editFuture.length === 0)
            return ;
        root.editPast = root.editPast.concat([root.editOps]);
        root.editOps = root.editFuture[root.editFuture.length - 1];
        root.editFuture = root.editFuture.slice(0, -1);
        root.editSelected = -1;
        root.editGroup = [];
    }

    // "#rrggbbaa" (QML would read 8 hex digits as #aarrggbb)
    function colourHex(c) {
        return "#" + [c.r, c.g, c.b, c.a].map((v) => Math.round(v * 255).toString(16).padStart(2, "0")).join("");
    }

    // A style pill or the colour panel changed `key` (colour, arrowRound, lineRound,
    // arrowOpen, boxRound, boxStyle): new shapes get it, and so does the
    // shape picked with Select. newStep: one undo step (false while the
    // same colour drag goes on).
    function setEditStyle(key, value, newStep) {
        const st = Object.assign({}, root.chosenEditStyle);
        st[key] = value;
        root.chosenEditStyle = st;
        // The text being typed takes it (stored when typing ends)
        if (root.editTyping) {
            const t = Object.assign({}, root.editTyping);
            if (key === "colour")
                t.c = value;
            if (key === "colour" && t.bc || key === "textFill" && value)
                t.bc = textBackground(t.c);
            if (key === "textFill" && !value)
                t.bc = "";
            root.editTyping = t;
            return ;
        }
        if (root.editTool !== "select")
            return ;
        // A group takes a colour (each shape its own way)
        if (root.editGroup.length > 0) {
            if (key !== "colour")
                return ;
            if (newStep)
                pushEditHistory();
            const ops = root.editOps.slice();
            for (const k of root.editGroup)
                ops[k] = styledOp(ops[k], key, value) || ops[k];
            root.editOps = ops;
            return ;
        }
        const i = root.editSelected;
        if (i < 0 || i >= root.editOps.length)
            return ;
        const op = styledOp(root.editOps[i], key, value);
        if (!op)
            return ;
        if (newStep)
            pushEditHistory();
        setEditOp(i, op);
    }

    // A copy of op with style `key` set to value, null if it doesn't apply
    function styledOp(src, key, value) {
        const op = Object.assign({}, src);
        if (key === "colour")
            // A highlight keeps its opacity
            op.c = op.t === "highlight" ? value.substr(0, 7) + op.c.substr(7) : value;
        else if (op.t === "arrow" && key === "arrowRound")
            op.r = value;
        else if (op.t === "line" && key === "lineRound")
            op.r = value;
        else if (op.t === "arrow" && key === "arrowOpen")
            op.o = value;
        else if (op.t === "rect" && key === "boxRound")
            op.r = value ? theme.editRadius : 0;
        else if (op.t === "ellipse" && key === "circleFill")
            op.f = value ? "fill" : undefined;
        else if (op.t === "rect" && key === "boxStyle")
            Object.assign(op, editBoxFields(value));
        else if (op.t === "text" && key === "textFill")
            Object.assign(op, value ? { "bc": textBackground(op.c), "r": theme.editRadius } : { "bc": undefined, "r": undefined });
        else
            return null;
        if (key === "colour" && op.t === "text" && op.bc)
            op.bc = textBackground(op.c);
        // A marker's number stays black or white, whichever stands out
        if (key === "colour" && op.t === "marker")
            op.tc = textBackground(op.c) === "#000000a0" ? "#000000ff" : "#ffffffff";
        return op;
    }

    // Select's picks: one index = a single shape (handles, all pills), more
    // = a group
    function pickEditShapes(list) {
        root.editSelected = list.length === 1 ? list[0] : -1;
        root.editGroup = list.length > 1 ? list : [];
    }

    // Shift/Ctrl+click: shape i in or out of the picked shapes
    function toggleEditShape(i) {
        const cur = root.editGroup.length > 0 ? root.editGroup.slice() : (root.editSelected >= 0 ? [root.editSelected] : []);
        const k = cur.indexOf(i);
        if (k === -1)
            cur.push(i);
        else
            cur.splice(k, 1);
        pickEditShapes(cur);
    }

    // A box's style fields for hqf-edit: f and b, left out for an outline
    function editBoxFields(style) {
        if (style === "fill" || style === "blur")
            return { f: style, b: theme.editBlur };
        return { f: undefined, b: undefined };
    }

    // The shapes go to hqf-edit in a file: brush strokes can make the JSON
    // too big for one command-line argument (128 KiB on Linux), and the
    // whole pipeline is one. hqf_annotate deletes the file.
    function writeEditJson() {
        const dir = Quickshell.env("XDG_RUNTIME_DIR") || "/tmp";
        const path = `${dir}/qsshot-edit-${Date.now()}-${Math.floor(Math.random() * 1e9)}.json`;
        editJsonFile.path = path;
        editJsonFile.setText(editJson());
        return path;
    }

    FileView {
        id: editJsonFile

        blockWrites: true
        atomicWrites: false
        printErrors: false
    }

    // What hqf-edit reads: the area's size and its shapes
    function editJson() {
        return JSON.stringify({ w: root.editArea.w, h: root.editArea.h, font: theme.editFont, ops: root.editOps });
    }

    // A text's background box: dark behind light text, light behind dark
    function textBackground(hex) {
        const n = (i) => parseInt(hex.substr(i, 2), 16) / 255;
        const lum = 0.2126 * n(1) + 0.7152 * n(3) + 0.0722 * n(5);
        return lum > 0.5 ? "#000000a0" : "#ffffffc8";
    }

    // Start typing: a new text with its box at (x, y), or text `index` again
    function startTyping(index, x, y) {
        commitTyping();
        const op = index >= 0 ? root.editOps[index] : null;
        if (op && op.t === "text") {
            root.editTyping = { "index": index, "x": op.x, "y": op.y, "text": op.text, "c": op.c, "bc": op.bc || "" };
        } else {
            const st = root.editStyle;
            root.editTyping = { "index": -1, "x": x, "y": y, "text": "", "c": st.colour, "bc": st.textFill ? textBackground(st.colour) : "" };
        }
        root.editTypingOp = null;
        root.editSelected = -1;
        root.editGroup = [];
    }

    function typedText(text) {
        if (root.editTyping)
            root.editTyping = Object.assign({}, root.editTyping, { "text": text });
    }

    // Done typing: keep the text (one undo step), or drop it when empty
    function commitTyping() {
        const t = root.editTyping, op = root.editTypingOp;
        root.editTyping = null;
        root.editTypingOp = null;
        if (!t)
            return ;
        const empty = !op || op.text.trim() === "";
        if (t.index < 0) {
            if (!empty)
                addEditOp(op);
        } else if (t.index < root.editOps.length) {
            if (empty) {
                pushEditHistory();
                root.editOps = root.editOps.filter((_, k) => k !== t.index);
            } else if (JSON.stringify(op) !== JSON.stringify(root.editOps[t.index])) {
                pushEditHistory();
                setEditOp(t.index, op);
            }
        }
    }

    function runCapture(cmd) {
        root._pendingCmd = cmd;
        root.capturing = true;
        captureDelayTimer.start();

        // Anything that may take a while: don't leave the frozen overlay up
        // meanwhile. Shrinking can take a second on a big screen too. Hidden
        // once the pipeline prints "hqf:captured" (grim must see the overlay,
        // and hiding the cursor first can take up to ~1.5 s).
        root.hideAfterCapture = (root.editActive && !root.editConfirmed) || root.shareActive || root.uploadActive || root.lensActive || root.ocrActive || theme.saveOptimise || root.upscaleMode !== "off";
    }

    property bool hideAfterCapture: false

    // Runs the HQF_MODE instant capture once every monitor has its frozen
    // frame. Called each time an overlay becomes ready; only the last call fires.
    function runInstantCapture() {
        if (root.instantCapture === "" || root.instantFired || root.capturing)
            return ;

        const overlays = overlayVariants.instances;
        let focused = null;
        for (let i = 0; i < overlays.length; i++) {
            const w = overlays[i];
            if (!w || !w.isReady)
                return ;

            if (w.isFocused)
                focused = w;

        }
        if (overlays.length === 0)
            return ;

        focused = focused || overlays[0];
        root.instantFired = true;
        if (root.instantCapture === "screen")
            saveScreenshot(0, 0, focused.modelData.width, focused.modelData.height, focused.modelData.name);
        else if (root.instantCapture === "allCombined")
            captureAllCombined();
        else
            captureAllSeparate();
    }

    function captureAllCombined() {
        const r = allScreensRect();
        saveScreenshot(r.x, r.y, r.width, r.height, "*");
    }

    // One image per monitor, all captured before any editing starts. Edit
    // opens them one by one. With temp they stay in the scratch dir (shared
    // one by one); the clipboard, Lens and OCR get the focused monitor.
    function captureAllSeparate() {
        if (root.capturing || root.picking)
            return ;

        const dir = screenshotsDir();
        const timestamp = Qt.formatDateTime(new Date(), "yyyy-MM-dd_hh-mm-ss");
        const screens = Quickshell.screens;
        const images = [];
        let focusedIndex = 0;
        for (let i = 0; i < screens.length; i++) {
            const s = screens[i];
            if (s.name === root.activeScreenName)
                focusedIndex = i;

            // -o grabs the whole output at its own scale
            images.push({
                "grim": "-o " + shellEscape(s.name),
                "base": `${dir}/screenshot-${timestamp}-${s.name}`,
                "focused": false
            });
        }
        if (images.length === 0)
            return ;

        images[focusedIndex].focused = true;
        root.lastTimestamp = timestamp;
        startCapture(images, dir);
    }

    // Private 0700 dir on tmpfs ($XDG_RUNTIME_DIR), removed when the script ends.
    readonly property string scratchDirCmd: "hqf_dir=$(mktemp -d \"${XDG_RUNTIME_DIR:-/tmp}/qsshot.XXXXXX\") || exit 1; "
        + "trap 'hqf_cursor_show; rm -rf \"$hqf_dir\"' EXIT; trap 'exit 130' HUP INT TERM; "

    // hqf_lens FILE URL...: put the image on the clipboard, open every image
    // search engine in the browser and ask the user to paste it (Ctrl+V).
    // Why not upload it ourselves: Lens ties the results to the session
    // cookie (NID) of whoever uploaded, so a results link from curl shows
    // "Expired visual search" in the user's browser. A local page that POSTs
    // the image doesn't work either: Google's consent cookie is SameSite=Lax,
    // so it isn't sent on that POST and EU/UK users land on the consent wall.
    // Pasting into the page uses the browser's own session, so it always works,
    // and the same goes for every other engine.
    // With OCR or Path on (hqf_lens_hold=1) the image is offered for one paste
    // per engine, and hqf_lens_wait lets the text or path take over after that.
    readonly property string lensFn: `hqf_lens_pid=
# hqf_lens FILE NPASTE URLS: put the image on the clipboard for the NPASTE
# engines that need a paste (0: leave the clipboard alone, every engine
# searches by link), then open every URL (one per line in URLS).
hqf_lens() {
    hqf_lf=$1; hqf_ln=$2
    if [ "$hqf_ln" -gt 0 ] && [ -n "$hqf_lens_hold" ]; then
        # One paste per engine, then hqf_lens_wait lets OCR text, the path
        # or the link take the clipboard. Each wl-copy serves a single paste.
        # The trap stops the running wl-copy too when hqf_lens_wait gives up.
        (
            hqf_c=
            trap 'kill "$hqf_c" 2>/dev/null; exit 0' TERM
            hqf_k=0
            while [ $hqf_k -lt $hqf_ln ]; do
                wl-copy --foreground --paste-once --type image/png < "$hqf_lf" &
                hqf_c=$!
                wait "$hqf_c" || break
                hqf_k=$((hqf_k + 1))
            done
        ) &
        hqf_lens_pid=$!
    elif [ "$hqf_ln" -gt 0 ]; then
        # Nothing else wants the clipboard: the image stays until you copy
        # something else. hqf_copy has already put it there (with the PNG
        # browsers paste), so only copy if it couldn't.
        [ -n "$hqf_copied" ] || wl-copy --type image/png < "$hqf_lf" || return 1
    fi
    hqf_lok=
    # One URL per line; no globbing ("?" in a URL is a glob character)
    set -f; hqf_oifs=$IFS; IFS='
'
    for hqf_u in $3; do setsid -f xdg-open "$hqf_u" >/dev/null 2>&1 && hqf_lok=1; done
    IFS=$hqf_oifs; set +f
    [ -n "$hqf_lok" ] || return 1
    if [ "$hqf_ln" -gt 0 ]; then
        notify-send -a HyprQuickFrame -t 10000 'Image search' "Press Ctrl+V in each page to search your screenshot: $hqf_lens_paste_names"
    fi
}
# Wait until every engine has had its paste (max 5 minutes)
hqf_lens_wait() {
    [ -n "$hqf_lens_pid" ] || return 0
    hqf_n=0
    while kill -0 "$hqf_lens_pid" 2>/dev/null && [ $hqf_n -lt 600 ]; do sleep 0.5; hqf_n=$((hqf_n + 1)); done
    hqf_lens_stop
}
# Stop serving one-paste offers now
hqf_lens_stop() { [ -z "$hqf_lens_pid" ] || kill "$hqf_lens_pid" 2>/dev/null; hqf_lens_pid=; }
`

    // hqf_ocr FILE: OCR with a vision model (hqf-ocr from scripts/ocr.rs, config from theme [ocr]),
    // put the text on the clipboard (replaces the image), notify with a preview.
    // A build in the repo (cargo build --release) wins over hqf-ocr on PATH,
    // so running from a checkout uses the code next to this file.
    // hqf_upload I DEST: upload image I with hqf-upload (scripts/upload.rs,
    // config from theme [upload]) and collect its link in hqf_links (one per
    // line); the focused image's link is hqf_link. The file sent is the saved
    // one, else a copy named like DEST (in the chosen type, stripped if
    // asked), so the host sees a proper name. A build in the repo wins over
    // hqf-upload on PATH.
    readonly property string uploadLocalBin: decodeURIComponent(Qt.resolvedUrl("target/release/hqf-upload").toString().replace(/^file:\/\//, ""))
    readonly property string uploadFn: `hqf_links=; hqf_link=; hqf_nlinks=0; hqf_upload_err=
hqf_upload_bin=${shellEscape(root.uploadLocalBin)}
hqf_upload() {
    hqf_has "$1" || return 0
    [ -x "$hqf_upload_bin" ] || hqf_upload_bin=$(command -v hqf-upload) || hqf_upload_bin=
    if [ -z "$hqf_upload_bin" ]; then hqf_upload_err="hqf-upload not found (cargo build --release)"; return 0; fi
    if [ -s "$hqf_dir/$1.out" ]; then hqf_uf=$(cat "$hqf_dir/$1.out")
    else
        hqf_un=$(basename -- "$2")
        if hqf_conv "$1"; then hqf_us=$(hqf_conv_path "$1")
        else hqf_us="$hqf_dir/$1.png"; hqf_un="\${hqf_un%.*}.png"; fi
        mkdir -p "$hqf_dir/up$1" && cp -f "$hqf_us" "$hqf_dir/up$1/$hqf_un" || { hqf_upload_err="could not prepare the file"; return 0; }
        hqf_uf="$hqf_dir/up$1/$hqf_un"
    fi
    if hqf_u=$(HQF_UPLOAD_EXPIRY="$hqf_expiry" HQF_UPLOAD_URL=${shellEscape(theme.uploadUrl)} HQF_UPLOAD_FILE_FIELD=${shellEscape(theme.uploadFileField)} HQF_UPLOAD_FIELDS=${shellEscape(theme.uploadFields.join("\n"))} HQF_UPLOAD_HEADERS=${shellEscape(theme.uploadHeaders.join("\n"))} HQF_UPLOAD_RESPONSE=${shellEscape(theme.uploadResponse)} HQF_UPLOAD_TIMEOUT=${shellEscape(theme.uploadTimeout)} "$hqf_upload_bin" "$hqf_uf" 2>"$hqf_dir/upload.err"); then
        hqf_links="\${hqf_links:+$hqf_links
}$hqf_u"; hqf_nlinks=$((hqf_nlinks + 1))
        [ "$1" != "$hqf_focus" ] || hqf_link=$hqf_u
    else hqf_upload_err=$(tail -n 1 "$hqf_dir/upload.err" | cut -c1-200); [ -n "$hqf_upload_err" ] || hqf_upload_err="hqf-upload failed"; fi
}
# Link mode: the links on the clipboard. If no upload worked, the image
# instead, so you still have something to paste (and Lens keeps it).
hqf_copy_link() {
    if [ -n "$hqf_links" ]; then printf '%s' "$hqf_links" | wl-copy --type text/plain && hqf_copied=link
    else hqf_lens_hold=; hqf_copy "$1" "$2"; fi
}
# Percent-encode a link for a search URL's query
hqf_urlenc() { printf '%s' "$1" | sed 's/%/%25/g; s/:/%3A/g; s#/#%2F#g; s/?/%3F/g; s/&/%26/g; s/=/%3D/g; s/#/%23/g; s/+/%2B/g; s/ /%20/g'; }
`

    // hqf_translate TEXT: open TEXT in the [translate] site (setsid -f
    // xdg-open, like image search). Google and Bing take the text in the
    // address and translate straight away; DeepL ignores text there unless
    // the source language is given, so it opens empty and you paste (OCR
    // has put the text on the clipboard). Text too long for the address
    // (Bing refuses URLs over ~4 KB, Google over ~16 KB) is pasted too.
    readonly property string translateFn: `hqf_translated=; hqf_tr_paste=; hqf_tr_err=; hqf_tr_name=
# hqf_urlenc_all TEXT: percent-encode every byte but letters, digits and -._~
hqf_urlenc_all() {
    printf '%s' "$1" | od -An -tx1 -v | LC_ALL=C awk 'BEGIN { for (i = 0; i < 256; i++) h[sprintf("%02x", i)] = i }
        { for (j = 1; j <= NF; j++) { c = h[$j]; if ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 46 || c == 95 || c == 126) printf "%c", c; else printf "%%%s", toupper($j) } }'
}
hqf_translate() {
    hqf_tl=$(hqf_urlenc_all ${shellEscape(root.translateLanguage)})
    hqf_tr_name=${shellEscape(root.translateSites[root.translateSite])}
    case ${shellEscape(root.translateSite)} in
        deepl) hqf_tr_url="https://www.deepl.com/translator"; hqf_tr_max=0 ;;
        bing) hqf_tr_url="https://www.bing.com/translator?from=auto-detect&to=$hqf_tl"; hqf_tr_max=3800 ;;
        *) hqf_tr_url="https://translate.google.com/?sl=auto&tl=$hqf_tl&op=translate"; hqf_tr_max=6000 ;;
    esac
    hqf_tr_paste=1
    if [ "$hqf_tr_max" -gt 0 ]; then
        hqf_te=$(hqf_urlenc_all "$1")
        if [ \${#hqf_te} -le "$hqf_tr_max" ]; then hqf_tr_url="$hqf_tr_url&text=$hqf_te"; hqf_tr_paste=; fi
    fi
    # The page opens empty: it needs the text on the clipboard, whatever
    # the Clipboard pill says
    if [ -n "$hqf_tr_paste" ] && [ -z "$hqf_ocr_copied" ]; then hqf_ocr_copy_text; fi
    if setsid -f xdg-open "$hqf_tr_url" >/dev/null 2>&1; then hqf_translated=1; else hqf_tr_err=1; fi
}
`

    // hqf-copy (scripts/clip.rs): a build in the repo wins over PATH, as for hqf-ocr
    readonly property string copyLocalBin: decodeURIComponent(Qt.resolvedUrl("target/release/hqf-copy").toString().replace(/^file:\/\//, ""))
    readonly property string editLocalBin: decodeURIComponent(Qt.resolvedUrl("target/release/hqf-edit").toString().replace(/^file:\/\//, ""))
    readonly property string ocrLocalBin: decodeURIComponent(Qt.resolvedUrl("target/release/hqf-ocr").toString().replace(/^file:\/\//, ""))
    readonly property string ocrFn: "hqf_ocr() { "
        + "notify-send -a HyprQuickFrame -t 4000 'Extracting text…' " + shellEscape("OCR with " + (theme.ocrModel || "deepseek-ocr:3b")) + "; "
        + "hqf_ocr_bin=" + shellEscape(root.ocrLocalBin) + "; "
        + "[ -x \"$hqf_ocr_bin\" ] || hqf_ocr_bin=$(command -v hqf-ocr) || hqf_ocr_bin=; "
        + "if [ -z \"$hqf_ocr_bin\" ]; then hqf_o='hqf-ocr not found. Run: cargo build --release (in the HyprQuickFrame folder)'; hqf_rc=127; "
        + "else hqf_o=$(HQF_OCR_PROVIDER=" + shellEscape(theme.ocrProvider) + " HQF_OCR_ENDPOINT=" + shellEscape(theme.ocrEndpoint)
        + " HQF_OCR_MODEL=" + shellEscape(theme.ocrModel) + " HQF_OCR_PROMPT=" + shellEscape(theme.ocrPrompt)
        + " HQF_OCR_API_KEY_ENV=" + shellEscape(theme.ocrApiKeyEnv) + " HQF_OCR_TIMEOUT=" + shellEscape(theme.ocrTimeout)
        + " HQF_OCR_TIDY=" + (theme.ocrTidy ? "true" : "false")
        + " \"$hqf_ocr_bin\" \"$1\" 2>&1); hqf_rc=$?; fi; "
        + "if [ $hqf_rc -ne 0 ]; then notify-send -u critical -a HyprQuickFrame 'OCR failed' \"$hqf_o\"; "
        + "elif [ -z \"$hqf_o\" ]; then notify-send -a HyprQuickFrame 'No text found' \"$([ -z \"$hqf_ocr_copy\" ] || echo 'The image is copied instead')\"; "
        + "else hqf_ocr_ok=1; hqf_ocr_title='Text found'; "
        + "if [ -n \"$hqf_ocr_copy\" ]; then hqf_ocr_copy_text && hqf_ocr_title='Text copied'; fi; "
        + "notify-send -a HyprQuickFrame \"$hqf_ocr_title\" \"$(printf '%s' \"$hqf_o\" | head -c 240)\"; fi; }; "
        // After Lens's pastes, put the text on the clipboard
        + "hqf_ocr_copy_text() { hqf_lens_wait; printf '%s' \"$hqf_o\" | wl-copy --type text/plain && hqf_ocr_copied=1; }; "

    // hqf_cursor_hide / hqf_cursor_show, shared by the pipeline and the
    // still grab at start (stillCmd). Need $hqf_dir for their scratch files.
    readonly property string cursorFns: `
# Hyprland (0.57, NVIDIA) draws the cursor into every capture, grim -c or
# not (not caused by the dynamic-cursors plugin: same with it off), so the
# cursor is made invisible around captures that must not show it: the clean
# still at start, and a live capture that can't be cut from the stills.
# cursor:invisible is global: hqf_cursor_show (also in the EXIT traps) puts
# it back. Lua configs refuse "keyword", so "eval" is the fallback. Nothing
# happens if the cursor is already invisible.
# Quickshell kills its children outright on exit (no EXIT trap), so a hide
# also starts a detached guard: if the marker file is still there after 4 s
# (longer than any hide), it turns the cursor back on itself.
# The cursor leaves captures 20-500 ms after the switch (~175 ms typical;
# slower with dynamic-cursors or a moving mouse), and nothing tells when.
# So hqf_cursor_hide watches a 64x64 square around the cursor (cur0 = with
# it). Still mouse: done once the 7x7 pixels at the hotspot changed and the
# square stopped changing (needing the hotspot keeps a blinking caret
# elsewhere in the square from counting). Moving mouse or moving picture:
# pixels can't tell, so it waits 1.1 s from the switch; 1.6 s at most.
# "hqf_cursor_hide settle" first waits (up to 8 tries) for the square to
# stop changing, so a fading-in overlay isn't taken for the cursor leaving.
hqf_cursor_hid=
hqf_cursor_set() {
    [ "$(hyprctl keyword cursor:invisible "$1" 2>/dev/null)" = ok ] && return 0
    [ "$(hyprctl eval "hl.config({cursor={invisible=$1}})" 2>/dev/null)" = ok ]
}
# hqf_ms: milliseconds in $hqf_t (whole seconds if date has no %N)
hqf_ms() { hqf_t=$(date +%s%3N 2>/dev/null); case $hqf_t in ''|*[!0-9]*) hqf_t=$(( $(date +%s) * 1000 )) ;; esac; }
# hqf_hot FILE: the 7x7 pixels at the hotspot of a 64x64 PPM square
hqf_hot() {
    hqf_r=0; hqf_y0=$((hqf_hy > 0 ? hqf_hy - 1 : 0)); hqf_x0=$((hqf_hx > 0 ? hqf_hx - 1 : 0))
    while [ "$hqf_r" -lt 7 ]; do
        od -An -v -tx1 -j $((13 + ((hqf_y0 + hqf_r) * 64 + hqf_x0) * 3)) -N 21 "$1" 2>/dev/null
        hqf_r=$((hqf_r + 1))
    done
}
hqf_sq() { timeout 2 grim -t ppm -g "$hqf_cg" "$hqf_dir/$1.ppm" 2>/dev/null; }
hqf_cursor_hide() {
    hqf_settle=$1
    case $(hyprctl getoption cursor:invisible -j 2>/dev/null) in *'"bool": false'*) ;; *) return 0 ;; esac
    hqf_cg=; hqf_moved=
    hqf_cp=$(hyprctl cursorpos 2>/dev/null)
    set -- $(printf '%s' "$hqf_cp" | tr -d ,)
    if [ $# -eq 2 ]; then
        hqf_gx=$(($1 > 32 ? $1 - 32 : 0)); hqf_gy=$(($2 > 32 ? $2 - 32 : 0))
        hqf_hx=$(($1 - hqf_gx)); hqf_hy=$(($2 - hqf_gy))
        [ "$hqf_hx" -le 56 ] && [ "$hqf_hy" -le 56 ] && hqf_cg="$hqf_gx,$hqf_gy 64x64"
    fi
    [ -n "$hqf_cg" ] && hqf_sq cur0 || hqf_cg=
    if [ -n "$hqf_cg" ] && [ "$hqf_settle" = settle ]; then
        hqf_n=0
        while [ "$hqf_n" -lt 8 ]; do
            hqf_n=$((hqf_n + 1))
            sleep 0.03
            hqf_sq cur1 || break
            cmp -s "$hqf_dir/cur0.ppm" "$hqf_dir/cur1.ppm" && break
            mv -f "$hqf_dir/cur1.ppm" "$hqf_dir/cur0.ppm"
        done
        rm -f "$hqf_dir/cur1.ppm"
    fi
    hqf_cursor_mark=$(mktemp "\${XDG_RUNTIME_DIR:-/tmp}/qsshot-cursor.XXXXXX") || hqf_cursor_mark=
    hqf_cursor_set true || { rm -f "$hqf_cursor_mark"; return 0; }
    hqf_ms; hqf_t0=$hqf_t
    hqf_cursor_hid=1
    [ -z "$hqf_cursor_mark" ] || setsid -f sh -c 'sleep 4; [ -e "$1" ] || exit 0; rm -f "$1"
        [ "$(hyprctl keyword cursor:invisible false 2>/dev/null)" = ok ] || hyprctl eval "hl.config({cursor={invisible=false}})"' \
        sh "$hqf_cursor_mark" </dev/null >/dev/null 2>&1
    if [ -z "$hqf_cg" ]; then sleep 1.1; return 0; fi
    hqf_hot0=$(hqf_hot "$hqf_dir/cur0.ppm")
    while :; do
        hqf_ms; hqf_el=$((hqf_t - hqf_t0))
        [ "$hqf_el" -ge 1600 ] && break
        [ "$(hyprctl cursorpos 2>/dev/null)" = "$hqf_cp" ] || hqf_moved=1
        if [ -n "$hqf_moved" ]; then
            [ "$hqf_el" -ge 1100 ] && break
            sleep 0.05; continue
        fi
        hqf_sq cur2 || { sleep 1.1; break; }
        if [ "$(hqf_hot "$hqf_dir/cur2.ppm")" != "$hqf_hot0" ]; then
            cmp -s "$hqf_dir/cur1.ppm" "$hqf_dir/cur2.ppm" && break
            [ "$hqf_el" -ge 1100 ] && break
        fi
        mv -f "$hqf_dir/cur2.ppm" "$hqf_dir/cur1.ppm"
        sleep 0.04
    done
    rm -f "$hqf_dir/cur0.ppm" "$hqf_dir/cur1.ppm" "$hqf_dir/cur2.ppm"
}
hqf_cursor_show() {
    [ -n "$hqf_cursor_hid" ] || return 0
    hqf_cursor_hid=
    hqf_cursor_set false
    rm -f "$hqf_cursor_mark"
}
`

    // Pipeline steps (see buildPipeline). Each takes an image index; the
    // image is "$hqf_dir/<i>.png" and "$hqf_dir/<i>.out" holds where it was
    // saved. Results are collected in hqf_* variables for hqf_notify.
    // hqf_share shares the saved file when there is one; with temp it shares
    // from the scratch dir, and kdeconnectd reads the file asynchronously, so
    // hqf_linger waits a moment before the EXIT trap deletes the dir.
    readonly property string pipelineFns: `
hqf_ocr_ok=; hqf_ocr_copied=; hqf_ncap=0; hqf_nsaved=0; hqf_nshared=0; hqf_copied=; hqf_save_err=; hqf_dev=; hqf_paths=; hqf_npaths=0; hqf_path_err=
hqf_share_nodev=; hqf_share_err=; hqf_shared_tmp=; hqf_lensed=; hqf_lens_err=; hqf_fmt_err=; hqf_copied_png=
hqf_has() { [ -s "$hqf_dir/$1.png" ]; }
hqf_path() {
    if [ -s "$hqf_dir/$1.out" ]; then cat "$hqf_dir/$1.out"
    elif [ -s "$(hqf_conv_path "$1")" ]; then hqf_conv_path "$1"
    else printf '%s' "$hqf_dir/$1.png"; fi
}
hqf_capture() {
    hqf_i=$1; shift
    # With freeze the stills are what the overlay shows: cut the shot from
    # them (no live cursor, no hide, no wait). Else, or if that fails: grim,
    # with the live cursor hidden when it doesn't belong ($hqf_cap_hide)
    if [ -n "$hqf_still" ] && hqf_still_cap "$hqf_dir/$hqf_i.png" "$@"; then hqf_ncap=$((hqf_ncap + 1)); return 0; fi
    [ -z "$hqf_cap_hide" ] || hqf_cursor_hide settle
    if timeout 5 grim -l 1 "$@" "$hqf_dir/$hqf_i.png"; then hqf_ncap=$((hqf_ncap + 1)); else rm -f "$hqf_dir/$hqf_i.png"; return 1; fi
}
# hqf_still_cap OUT (-g "X,Y WxH" | -o NAME): the area from the stills
# ($hqf_still/$hqf_still_pre-NAME.ppm: n = clean, c = with the cursor;
# monitors in $hqf_mons: "NAME X Y W H" lines), plus the cursor patch
# ($hqf_patch "X Y W H", only on n) when the cursor is shown. Only for
# scale 1 monitors (still pixels = layout pixels); else it returns 1 and
# grim captures the overlay as before. Area outside every monitor stays
# transparent.
hqf_still_cap() {
    hqf_o=$1; shift
    case $1 in
        -o) hqf_r=$(printf '%s\n' "$hqf_mons" | while read -r n x y w h; do [ "$n" = "$2" ] && echo "$x $y $w $h"; done) ;;
        -g) hqf_r=$(printf '%s' "$2" | tr ',x' '  ') ;;
        *) return 1 ;;
    esac
    set -- $hqf_r
    [ $# -eq 4 ] || return 1
    hqf_rx=$1; hqf_ry=$2; hqf_rw=$3; hqf_rh=$4
    [ "$hqf_rw" -gt 0 ] && [ "$hqf_rh" -gt 0 ] || return 1
    hqf_find_im || return 1
    set -- -size "\${hqf_rw}x\${hqf_rh}" xc:none
    hqf_cov=0
    while read -r n x y w h; do
        [ -n "$n" ] || continue
        hqf_x1=$((hqf_rx > x ? hqf_rx : x)); hqf_y1=$((hqf_ry > y ? hqf_ry : y))
        hqf_x2=$((hqf_rx + hqf_rw < x + w ? hqf_rx + hqf_rw : x + w)); hqf_y2=$((hqf_ry + hqf_rh < y + h ? hqf_ry + hqf_rh : y + h))
        [ "$hqf_x1" -lt "$hqf_x2" ] && [ "$hqf_y1" -lt "$hqf_y2" ] || continue
        hqf_f="$hqf_still/$hqf_still_pre-$n.ppm"
        { read -r hqf_m; read -r hqf_d; } 2>/dev/null < "$hqf_f" || return 1
        [ "$hqf_d" = "$w $h" ] || return 1
        set -- "$@" "(" "$hqf_f" -crop "$((hqf_x2 - hqf_x1))x$((hqf_y2 - hqf_y1))+$((hqf_x1 - x))+$((hqf_y1 - y))" +repage ")" \
            -geometry "+$((hqf_x1 - hqf_rx))+$((hqf_y1 - hqf_ry))" -composite
        hqf_cov=$((hqf_cov + (hqf_x2 - hqf_x1) * (hqf_y2 - hqf_y1)))
    done <<EOF
$hqf_mons
EOF
    [ "$hqf_cov" -gt 0 ] || return 1
    if [ -n "$hqf_patch" ]; then
        read -r hqf_px hqf_py hqf_pw hqf_ph <<EOF
$hqf_patch
EOF
        hqf_px=$((hqf_px - hqf_rx)); hqf_py=$((hqf_py - hqf_ry))
        # Only if the patch touches the area
        if [ "$hqf_px" -lt "$hqf_rw" ] && [ "$hqf_py" -lt "$hqf_rh" ] && [ $((hqf_px + hqf_pw)) -gt 0 ] && [ $((hqf_py + hqf_ph)) -gt 0 ]; then
            [ "$hqf_px" -lt 0 ] || hqf_px="+$hqf_px"; [ "$hqf_py" -lt 0 ] || hqf_py="+$hqf_py"
            set -- "$@" "$hqf_still/patch.ppm" -geometry "$hqf_px$hqf_py" -composite
        fi
    fi
    [ "$hqf_cov" -eq $((hqf_rw * hqf_rh)) ] && set -- "$@" -alpha off
    timeout 30 "$hqf_im" "$@" -define png:compression-level=1 "PNG:$hqf_o" 2>/dev/null && [ -s "$hqf_o" ]
}
# hqf_png_size FILE: set hqf_iw and hqf_ih from the PNG header (IHDR).
hqf_png_size() {
    set -- $(od -An -tu1 -j16 -N8 "$1" 2>/dev/null)
    [ $# -eq 8 ] || return 1
    hqf_iw=$(( ($1 << 24) + ($2 << 16) + ($3 << 8) + $4 )); hqf_ih=$(( ($5 << 24) + ($6 << 16) + ($7 << 8) + $8 ))
    [ "$hqf_iw" -gt 0 ] && [ "$hqf_ih" -gt 0 ]
}
# hqf_upscale I: make image I $hqf_up_scale times bigger with upscayl-bin
# (Real-ESRGAN): always, or in auto mode only when its short side is under
# $hqf_up_min pixels. upscayl-bin exits 0 even with a missing model, so the
# model file and the result's size are checked. On any failure the image
# stays as it was and hqf_up_err says why.
hqf_nup=0; hqf_up_err=
hqf_upscale() {
    hqf_has "$1" || return 0
    hqf_png_size "$hqf_dir/$1.png" || return 0
    if [ "$hqf_up_mode" = auto ]; then
        hqf_ue=$hqf_iw; [ "$hqf_ih" -ge "$hqf_ue" ] || hqf_ue=$hqf_ih
        [ "$hqf_ue" -lt "$hqf_up_min" ] || return 0
    fi
    hqf_uw=$((hqf_iw * hqf_up_scale)); hqf_uh=$((hqf_ih * hqf_up_scale))
    hqf_ub=$hqf_up_bin; hqf_um=$hqf_up_models
    case "$hqf_ub" in "~/"*) hqf_ub="$HOME/\${hqf_ub#"~/"}" ;; esac
    case "$hqf_um" in "~/"*) hqf_um="$HOME/\${hqf_um#"~/"}" ;; esac
    [ -n "$hqf_ub" ] || hqf_ub=$(command -v upscayl-bin) || { hqf_up_err="upscayl-bin not found (install upscayl-ncnn)"; return 0; }
    [ -x "$hqf_ub" ] || { hqf_up_err="cannot run $hqf_ub"; return 0; }
    if [ -z "$hqf_um" ]; then
        hqf_ud=$(dirname -- "$(readlink -f -- "$hqf_ub")")
        for hqf_x in "$hqf_ud/../share/models" "$hqf_ud/../models"; do
            if [ -d "$hqf_x" ]; then hqf_um=$(readlink -f -- "$hqf_x"); break; fi
        done
    fi
    hqf_umn=$hqf_up_model
    if [ -z "$hqf_umn" ]; then
        for hqf_x in realesrgan-x4plus upscayl-standard-4x; do
            if [ -s "$hqf_um/$hqf_x.param" ]; then hqf_umn=$hqf_x; break; fi
        done
    fi
    if [ -z "$hqf_umn" ] || [ ! -s "$hqf_um/$hqf_umn.param" ]; then
        hqf_up_err="model \${hqf_umn:-realesrgan-x4plus} not found in \${hqf_um:-the models folder}"; return 0
    fi
    hqf_uo="$hqf_dir/$1.up.png"
    if timeout 120 "$hqf_ub" -i "$hqf_dir/$1.png" -o "$hqf_uo" -s "$hqf_up_scale" -n "$hqf_umn" -m "$hqf_um" -f png >/dev/null 2>&1 \\
        && hqf_png_size "$hqf_uo" && [ "$hqf_iw" -eq "$hqf_uw" ] && [ "$hqf_ih" -eq "$hqf_uh" ]; then
        mv -f "$hqf_uo" "$hqf_dir/$1.png"; hqf_nup=$((hqf_nup + 1))
    else
        rm -f "$hqf_uo"; hqf_up_err="upscayl-bin failed"
    fi
}
# hqf_annotate I FILE: draw the overlay's shapes (JSON in FILE, deleted
# after) into image I (hqf-edit; a
# build in the repo wins over PATH). On failure the image stays as it was
# and hqf_edit_err says why.
hqf_edit_err=
hqf_annotate() {
    hqf_annotate_run "$@"
    rm -f "$2"
}
hqf_annotate_run() {
    hqf_has "$1" || return 0
    hqf_eb=$hqf_edit_bin
    [ -x "$hqf_eb" ] || hqf_eb=$(command -v hqf-edit) || { hqf_edit_err="hqf-edit not found (cargo build --release)"; return 0; }
    hqf_x=$("$hqf_eb" "$hqf_dir/$1.png" - < "$2" 2>&1) || hqf_edit_err="\${hqf_x:-hqf-edit failed}"
}
hqf_edit() {
    hqf_has "$1" || return 0
    hqf_f="$hqf_dir/$1.png"; hqf_s="$hqf_dir/$1.saved.png"
    HQF_COPY="$hqf_dir/$1.copied.png"; export HQF_COPY
    satty --filename "$hqf_f" --output-filename "$hqf_s" --early-exit --init-tool brush \\
        --actions-on-enter save-to-clipboard --copy-command 'tee "$HQF_COPY" | wl-copy --type image/png'
    if [ -s "$hqf_s" ] && { [ ! -s "$HQF_COPY" ] || [ "$hqf_s" -nt "$HQF_COPY" ]; }; then mv -f "$hqf_s" "$hqf_f"
    elif [ -s "$HQF_COPY" ]; then mv -f "$HQF_COPY" "$hqf_f"
    else rm -f "$hqf_f"; fi
    rm -f "$hqf_s" "$HQF_COPY"
}
# hqf_clip_png I: set hqf_cl to a PNG of image I, for the clipboard and image
# search. With $hqf_strip it has no metadata (the PNG result if the type is
# PNG, else a quick stripped PNG).
hqf_clip_png() {
    hqf_cl="$hqf_dir/$1.png"
    [ -n "$hqf_strip" ] || return 0
    if [ "$hqf_fmt" = PNG ] && hqf_conv "$1"; then hqf_cl=$(hqf_conv_path "$1")
    elif hqf_find_im && timeout 30 "$hqf_im" "$hqf_dir/$1.png" -strip -quality 10 "PNG:$hqf_dir/$1.clip.png" >/dev/null 2>&1; then
        hqf_cl="$hqf_dir/$1.clip.png"
    fi
}
# hqf_copy I DEST: put image I on the clipboard in every form apps paste.
# Apps only take the types they know, and most only know image/png (a JPEG
# or WebP alone pastes nothing in Chromium/Electron apps such as Discord).
# hqf-copy offers them all at once: the chosen type, a PNG, and the file
# itself (a copy kept like hqf_keep, named like DEST), which apps that take
# files (Discord, browsers, file managers) attach in the chosen type.
# Without hqf-copy: just the PNG, with wl-copy.
hqf_copy() {
    hqf_has "$1" || return 0
    hqf_clip_png "$1"
    [ -x "$hqf_copy_bin" ] || hqf_copy_bin=$(command -v hqf-copy) || hqf_copy_bin=
    if [ -n "$hqf_copy_bin" ]; then
        hqf_ci=
        if [ "$hqf_fmt" != PNG ] && hqf_conv "$1"; then hqf_ci="$hqf_mime=$(hqf_conv_path "$1")"; fi
        hqf_keep "$1" "$2" || hqf_p=
        set -- "image/png=$hqf_cl"
        [ -z "$hqf_ci" ] || set -- "$hqf_ci" "$@"
        [ -z "$hqf_p" ] || set -- "$@" --uri "$hqf_p"
        if "$hqf_copy_bin" "$@"; then hqf_copied=1; return 0; fi
    fi
    if wl-copy --type image/png < "$hqf_cl"; then hqf_copied=1; hqf_copied_png=1; fi
}
# hqf_keep I DEST: copy image I (in $hqf_fmt, or PNG if that
# can't be written) to a per-user folder in /tmp that outlives the scratch
# dir, named like DEST would be. Sets hqf_p to the new path (no subshell,
# so hqf_conv can still set hqf_fmt_err).
hqf_keep() {
    hqf_p=
    hqf_kd="\${TMPDIR:-/tmp}/qsshot-$(id -u)"
    mkdir -p -m 700 "$hqf_kd" 2>/dev/null
    # Refuse a folder someone else made (or a symlink planted in /tmp)
    { [ -d "$hqf_kd" ] && [ ! -L "$hqf_kd" ] && [ -O "$hqf_kd" ]; } || return 1
    # Every copied image keeps a file here (for pasting it as a file), so
    # drop ones older than a day
    find "$hqf_kd" -maxdepth 1 -type f -mmin +1440 -delete 2>/dev/null
    hqf_n=$(basename -- "$2")
    if hqf_conv "$1"; then hqf_src=$(hqf_conv_path "$1")
    else hqf_src="$hqf_dir/$1.png"; hqf_n="\${hqf_n%.*}.png"; fi
    cp -f "$hqf_src" "$hqf_kd/$hqf_n" && hqf_p="$hqf_kd/$hqf_n"
}
# hqf_copy_path I DEST [I DEST ...]: put the files' paths on the clipboard as
# text, one per line: the saved file, else (Temp, or saving failed) a kept copy.
hqf_copy_path() {
    while [ $# -ge 2 ]; do
        if hqf_has "$1"; then
            if [ -s "$hqf_dir/$1.out" ]; then hqf_p=$(cat "$hqf_dir/$1.out")
            else hqf_keep "$1" "$2" || hqf_p=; fi
            if [ -z "$hqf_p" ]; then hqf_path_err=1
            else
                hqf_paths="\${hqf_paths:+$hqf_paths
}$hqf_p"; hqf_npaths=$((hqf_npaths + 1))
            fi
        fi
        shift 2
    done
    [ -n "$hqf_paths" ] || return 0
    printf '%s' "$hqf_paths" | wl-copy --type text/plain && hqf_copied=path
}
hqf_lens_restore() {
    # Nothing to put back if no engine needed a paste (no hold ran)
    [ -n "$hqf_lens_pid" ] || return 0
    hqf_r=$hqf_paths; [ "$hqf_copied" != link ] || hqf_r=$hqf_links
    [ -n "$hqf_r" ] || return 0
    hqf_lens_wait; printf '%s' "$hqf_r" | wl-copy --type text/plain
}
# hqf_convert SRC DST: write SRC in format $hqf_fmt with ImageMagick 7
# (magick) or 6 (convert). The "FMT:" prefix picks the coder, whatever the
# file is called. With $hqf_strip, -strip drops all metadata (EXIF, XMP,
# comments, profiles, and the dates ImageMagick itself writes into PNGs).
# Fails if no ImageMagick is installed.
hqf_im=
hqf_find_im() { [ -n "$hqf_im" ] || hqf_im=$(command -v magick || command -v convert); }
hqf_convert() {
    hqf_find_im || return 1
    hqf_sx=; [ -z "$hqf_strip" ] || hqf_sx=-strip
    # PNG with shrink on: fast zlib level 1 like grim (quality 15) unless
    # set; hqf_shrink squeezes it afterwards, off the clipboard's path.
    # Without shrink, ImageMagick's default level keeps the file small.
    hqf_q=$hqf_quality
    if [ "$hqf_q" -eq 0 ] && [ "$hqf_fmt" = PNG ] && [ -n "$hqf_opt" ]; then hqf_q=15; fi
    if [ "$hqf_q" -gt 0 ]; then timeout 60 "$hqf_im" "$1" $hqf_sx -quality "$hqf_q" "$hqf_fmt:$2"
    else timeout 60 "$hqf_im" "$1" $hqf_sx "$hqf_fmt:$2"; fi
}
# hqf_same A B: true if A and B decode to exactly the same pixels.
hqf_same() {
    case "$hqf_im" in
        */magick) hqf_ae=$(timeout 60 "$hqf_im" compare -metric AE "$1" "$2" null: 2>&1) ;;
        *) hqf_ae=$(timeout 60 compare -metric AE "$1" "$2" null: 2>&1) ;;
    esac || return 1
    case "$hqf_ae" in 0|"0 "*) return 0 ;; *) return 1 ;; esac
}
# hqf_shrink FILE: with $hqf_opt, make FILE (type $hqf_fmt) smaller without
# changing a single pixel. Tries a few lossless encodings at once and keeps
# the smallest, only if it is smaller than FILE and hqf_same says every pixel
# matches. Otherwise FILE stays exactly as it was, so it is never bigger.
#   PNG:  oxipng if installed (it tries every filter and wins), else
#         ImageMagick at zlib level 9
#   TIFF: Zip and LZW with a predictor (the default is no compression)
#   JPEG: jpegtran -optimize -progressive if installed (rewrites the coding
#         only; the image data is untouched)
# Other types (lossy WebP/AVIF/HEIC/JXL, QOI, BMP, ...) have no lossless
# re-encode, so they are left alone.
hqf_sz0=0; hqf_sz1=0
hqf_shrink() {
    [ -n "$hqf_opt" ] && hqf_find_im || return 0
    hqf_b=$1; hqf_pids=
    hqf_sx=; [ -z "$hqf_strip" ] || hqf_sx=-strip
    case "$hqf_fmt" in
        PNG)
            if command -v oxipng >/dev/null 2>&1; then
                timeout 60 oxipng -q -o 2 --out "$hqf_b.c1" "$hqf_b" >/dev/null 2>&1 & hqf_pids="$hqf_pids $!"
            else
                timeout 60 "$hqf_im" "$hqf_b" $hqf_sx -quality 95 "PNG:$hqf_b.c1" >/dev/null 2>&1 & hqf_pids="$hqf_pids $!"
            fi ;;
        TIFF)
            timeout 60 "$hqf_im" "$hqf_b" $hqf_sx -compress Zip -define tiff:predictor=2 "TIFF:$hqf_b.c1" >/dev/null 2>&1 & hqf_pids="$hqf_pids $!"
            timeout 60 "$hqf_im" "$hqf_b" $hqf_sx -compress LZW -define tiff:predictor=2 "TIFF:$hqf_b.c2" >/dev/null 2>&1 & hqf_pids="$hqf_pids $!" ;;
        JPEG)
            if command -v jpegtran >/dev/null 2>&1; then
                hqf_cp=all; [ -z "$hqf_strip" ] || hqf_cp=none
                timeout 60 jpegtran -optimize -progressive -copy "$hqf_cp" -outfile "$hqf_b.c1" "$hqf_b" >/dev/null 2>&1 & hqf_pids="$hqf_pids $!"
            fi ;;
    esac
    [ -n "$hqf_pids" ] || return 0
    # Only these jobs: a plain "wait" would also wait for Lens's wl-copy
    wait $hqf_pids
    hqf_bs=$(wc -c < "$hqf_b"); hqf_sz0=$((hqf_sz0 + hqf_bs)); hqf_best=
    for hqf_x in "$hqf_b.c1" "$hqf_b.c2"; do
        [ -s "$hqf_x" ] || continue
        hqf_xs=$(wc -c < "$hqf_x")
        if [ "$hqf_xs" -lt "$hqf_bs" ] && hqf_same "$hqf_b" "$hqf_x"; then hqf_best=$hqf_x; hqf_bs=$hqf_xs; fi
    done
    [ -z "$hqf_best" ] || mv -f "$hqf_best" "$hqf_b"
    rm -f "$hqf_b.c1" "$hqf_b.c2"
    hqf_sz1=$((hqf_sz1 + hqf_bs))
}
# hqf_conv I: make image I (after editing) in $hqf_fmt, once (stripped if
# asked); later calls reuse the result. For PNG with neither strip
# nor shrink on there is nothing to do, so it fails and callers use the
# capture as it is. It also fails when the format can't be written; then
# callers use the PNG and hqf_fmt_err tells the user.
hqf_conv_path() { printf '%s' "$hqf_dir/conv-$1.$hqf_ext"; }
hqf_conv() {
    if [ "$hqf_fmt" = PNG ] && [ -z "$hqf_strip$hqf_opt" ]; then return 1; fi
    [ ! -e "$hqf_dir/$1.convfail" ] || return 1
    [ ! -s "$(hqf_conv_path "$1")" ] || return 0
    # PNG without strip: a copy of the capture itself, for hqf_shrink_img,
    # so the result can only get smaller than what grim wrote
    if [ "$hqf_fmt" = PNG ] && [ -z "$hqf_strip" ]; then cp -f "$hqf_dir/$1.png" "$hqf_dir/$1.tmp"
    else hqf_convert "$hqf_dir/$1.png" "$hqf_dir/$1.tmp" >/dev/null 2>&1; fi && [ -s "$hqf_dir/$1.tmp" ] && {
        mv -f "$hqf_dir/$1.tmp" "$(hqf_conv_path "$1")"; return 0
    }
    rm -f "$hqf_dir/$1.tmp"; : > "$hqf_dir/$1.convfail"
    [ "$hqf_fmt" = PNG ] || hqf_fmt_err=1
    return 1
}
# hqf_shrink_img I: shrink image I's converted file in place, once. A
# separate step after the clipboard copy (wl-copy has read the file by then),
# so the clipboard doesn't wait for it.
hqf_shrink_img() {
    hqf_has "$1" || return 0
    [ ! -e "$hqf_dir/$1.shrunk" ] || return 0
    : > "$hqf_dir/$1.shrunk"
    if hqf_conv "$1"; then hqf_shrink "$(hqf_conv_path "$1")"; fi
}
# hqf_save I DEST: save image I as DEST in $hqf_fmt. If the format can't be
# written, saves "<DEST minus extension>.png" instead.
hqf_save() {
    hqf_has "$1" || return 0
    mkdir -p "$(dirname -- "$2")" || { hqf_save_err=1; return 0; }
    if hqf_conv "$1"; then hqf_src=$(hqf_conv_path "$1"); hqf_dest=$2
    elif [ "$hqf_fmt" = PNG ]; then hqf_src="$hqf_dir/$1.png"; hqf_dest=$2
    else hqf_src="$hqf_dir/$1.png"; hqf_dest="\${2%.*}.png"; fi
    if cp -f "$hqf_src" "$hqf_dest"; then
        printf '%s' "$hqf_dest" > "$hqf_dir/$1.out"; hqf_nsaved=$((hqf_nsaved + 1))
    else hqf_save_err=1; fi
}
hqf_share() {
    hqf_has "$1" || return 0
    # With temp nothing is saved: send the image in the chosen type anyway
    hqf_conv "$1" || :
    if [ -z "$hqf_dev" ]; then
        hqf_dev=$(timeout 5 kdeconnect-cli -a --id-only 2>/dev/null | head -n 1)
        [ -n "$hqf_dev" ] || hqf_dev=none
    fi
    if [ "$hqf_dev" = none ]; then hqf_share_nodev=1; return 0; fi
    hqf_p=$(hqf_path "$1")
    if timeout 10 kdeconnect-cli -d "$hqf_dev" --share "$hqf_p" >/dev/null 2>&1; then
        hqf_nshared=$((hqf_nshared + 1))
        case "$hqf_p" in "$hqf_dir"/*) hqf_shared_tmp=1 ;; esac
    else hqf_share_err=1; fi
}
hqf_share_clipboard() {
    [ "$hqf_nshared" -gt 0 ] || return 0
    sleep 0.2; timeout 5 kdeconnect-cli -d "$hqf_dev" --send-clipboard >/dev/null 2>&1
}
# hqf_lens_image I [PAGE TEMPLATE NAME]...: image search for image I. An
# engine with a TEMPLATE searches by the uploaded link ($hqf_link) when
# there is one; the rest open PAGE, where you paste the image.
# The image goes to other sites: hqf_clip_png strips its metadata if asked
hqf_lens_paste_names=; hqf_lens_link_names=
hqf_lens_image() {
    hqf_has "$1" || return 0
    hqf_clip_png "$1"
    hqf_l=$hqf_cl
    shift
    hqf_lurls=; hqf_lnp=0; hqf_ph='{url}'
    hqf_lenc=; [ -z "$hqf_link" ] || hqf_lenc=$(hqf_urlenc "$hqf_link")
    while [ $# -ge 3 ]; do
        if [ -n "$2" ] && [ -n "$hqf_lenc" ]; then
            hqf_lu="\${2%%"$hqf_ph"*}$hqf_lenc\${2#*"$hqf_ph"}"
            hqf_lens_link_names="\${hqf_lens_link_names:+$hqf_lens_link_names, }$3"
        else
            hqf_lu=$1; hqf_lnp=$((hqf_lnp + 1))
            hqf_lens_paste_names="\${hqf_lens_paste_names:+$hqf_lens_paste_names, }$3"
        fi
        hqf_lurls="\${hqf_lurls:+$hqf_lurls
}$hqf_lu"
        shift 3
    done
    if hqf_lens "$hqf_l" "$hqf_lnp" "$hqf_lurls"; then hqf_lensed=1; else hqf_lens_err=1; fi
}
hqf_note() { if [ -n "$hqf_body" ]; then hqf_body="$hqf_body
$1"; else hqf_body=$1; fi; }
hqf_notify() {
    hqf_title=; hqf_body=
    if [ "$hqf_nsaved" -gt 1 ]; then hqf_title="$hqf_nsaved Screenshots Saved"; hqf_note "Saved to $hqf_pics"
    elif [ "$hqf_nsaved" -eq 1 ]; then hqf_title="Screenshot Saved"; hqf_note "Saved to $hqf_pics"; fi
    if [ "$hqf_fmt" != PNG ] && { [ "$hqf_nsaved" -gt 0 ] || { [ -n "$hqf_copied" ] && [ -z "$hqf_ocr_copied" ]; }; }; then
        if [ "$hqf_nsaved" -eq 0 ] && [ -n "$hqf_copied_png" ]; then hqf_note "Copied as PNG: hqf-copy not found (cargo build --release)"
        elif [ -n "$hqf_fmt_err" ]; then if hqf_find_im; then hqf_note "PNG used: ImageMagick could not write $hqf_fmt"; else hqf_note "PNG used: ImageMagick is not installed (needed for $hqf_fmt)"; fi
        else hqf_note "File type: $hqf_ext"; fi
    fi
    if [ -n "$hqf_save_err" ]; then hqf_note "Could not save to $hqf_pics"; fi
    if [ "$hqf_nup" -gt 1 ]; then hqf_note "$hqf_nup images upscaled \${hqf_up_scale}x"
    elif [ "$hqf_nup" -eq 1 ]; then hqf_note "Upscaled \${hqf_up_scale}x"; fi
    if [ -n "$hqf_up_err" ]; then hqf_note "Not upscaled: $hqf_up_err"; fi
    if [ -n "$hqf_edit_err" ]; then hqf_note "Drawings not added: $hqf_edit_err"; fi
    if [ "$hqf_sz1" -lt "$hqf_sz0" ]; then
        hqf_note "Shrunk losslessly: $(( (hqf_sz0 - hqf_sz1) * 100 / hqf_sz0 ))% smaller ($((hqf_sz0 / 1024)) KB → $((hqf_sz1 / 1024)) KB)"
    fi
    # OCR already showed its own "Text copied" preview, and the image is no
    # longer on the clipboard, so say nothing about the clipboard here
    if [ -n "$hqf_ocr_copied" ]; then :
    elif [ -n "$hqf_path_err" ] && [ -z "$hqf_copied" ]; then hqf_note "Path not copied: could not keep the file in \${TMPDIR:-/tmp}"
    elif [ "$hqf_copied" = link ]; then
        if [ "$hqf_nlinks" -gt 1 ]; then hqf_note "$hqf_nlinks links copied to clipboard"; else hqf_note "Link copied to clipboard"; fi
        [ -n "$hqf_title" ] || hqf_title="Screenshot Uploaded"
    elif [ "$hqf_copied" = path ]; then
        if [ "$hqf_npaths" -gt 1 ]; then hqf_note "$hqf_npaths paths copied to clipboard"; else hqf_note "Path copied to clipboard"; fi
        [ -n "$hqf_title" ] || hqf_title="Screenshot Path Copied"
    elif [ -n "$hqf_copied" ]; then
        if [ "$hqf_ncap" -gt 1 ]; then hqf_note "Focused monitor copied to clipboard"; else hqf_note "Copied to clipboard"; fi
        [ -n "$hqf_title" ] || hqf_title="Screenshot Copied"
    fi
    if [ "$hqf_nshared" -gt 1 ]; then hqf_note "$hqf_nshared sent to phone"
    elif [ "$hqf_nshared" -eq 1 ]; then hqf_note "Sent to phone"; fi
    if [ -n "$hqf_share_nodev" ]; then hqf_note "Not shared: no reachable KDE Connect device"; fi
    if [ -n "$hqf_share_err" ]; then hqf_note "Sharing to phone failed"; fi
    if [ "$hqf_nlinks" -gt 0 ]; then
        [ -n "$hqf_title" ] || hqf_title="Screenshot Uploaded"
        if [ "$hqf_nlinks" -gt 1 ]; then hqf_note "$hqf_nlinks uploaded, links expire in $hqf_expiry:"; else hqf_note "Uploaded, link expires in $hqf_expiry:"; fi
        hqf_note "$hqf_links"
    fi
    if [ -n "$hqf_upload_err" ]; then hqf_note "Upload failed: $hqf_upload_err"; fi
    if [ -n "$hqf_lensed" ]; then
        [ -z "$hqf_lens_link_names" ] || hqf_note "Image search by link: $hqf_lens_link_names"
        [ -z "$hqf_lens_paste_names" ] || hqf_note "Image search opened ($hqf_lens_paste_names): press Ctrl+V in each"
    fi
    if [ -n "$hqf_lens_err" ]; then hqf_note "Could not open image search"; fi
    # A prefilled page shows itself; only say so when a paste is needed
    if [ -n "$hqf_translated" ] && [ -n "$hqf_tr_paste" ]; then hqf_note "$hqf_tr_name opened: press Ctrl+V to translate the text"; fi
    if [ -n "$hqf_tr_err" ]; then hqf_note "Could not open $hqf_tr_name"; fi
    [ -n "$hqf_body" ] || return 0
    [ -n "$hqf_title" ] || hqf_title="Screenshot"
    if [ -s "$hqf_dir/$hqf_focus.out" ]; then
        hqf_p=$(cat "$hqf_dir/$hqf_focus.out")
        notify-send -a HyprQuickFrame -i "$hqf_p" -h "string:image-path:$hqf_p" "$hqf_title" "$hqf_body"
    else notify-send -a HyprQuickFrame "$hqf_title" "$hqf_body"; fi
}
hqf_linger() { if [ -n "$hqf_shared_tmp" ]; then sleep 3; fi; }
`

    property string _pendingCmd: ""

    Timer {
        id: captureDelayTimer
        interval: 100
        repeat: false
        onTriggered: {
            screenshotProcess.command = ["sh", "-c", root._pendingCmd];
            screenshotProcess.running = true;
        }
    }


    Component.onCompleted: {
        connectivityProcess.running = true;
        if (theme.ready)
            startStills();
    }

    Connections {
        target: theme
        function onReadyChanged() {
            if (theme.ready)
                root.startStills();
        }
    }

    function startStills() {
        if (stillProcess.running || stillsDone)
            return;
        if (!theme.freeze) {
            stillsDone = true;
            return;
        }
        const outs = Quickshell.screens.map((sc) => shellEscape(sc.name)).join(" ");
        stillProcess.command = ["sh", "-c", root.cursorFns + `hqf_mons=${shellEscape(monitorTable())}\n` + root.stillCmd(outs)];
        stillProcess.running = true;
    }

    // "NAME X Y W H" per monitor, in layout coordinates, for the shell
    function monitorTable() {
        return Quickshell.screens.map((sc) => `${sc.name} ${sc.x} ${sc.y} ${sc.width} ${sc.height}`).join("\n");
    }

    // Grabs every output and a box around the cursor (112x112, inside its
    // monitor), hides the cursor, grabs the outputs again, puts the cursor
    // back, prints "DIR [X Y W H]": the box only if the content under it
    // stood still (two grabs of it 60 ms apart, after the clean ones, are
    // the same). A detached cleaner deletes the stills once quickshell
    // ($PPID) is gone.
    function stillCmd(outs) {
        return `
r=\${XDG_RUNTIME_DIR:-/tmp}
# Stills left by a run that was killed before its cleaner could start
find "$r" -maxdepth 1 -name 'qsshot-still.*' -user "$(id -u)" -mmin +10 -exec rm -rf {} + 2>/dev/null
d=$(mktemp -d "$r/qsshot-still.XXXXXX") || exit 1
hqf_dir=$d; hqf_keep=
trap 'hqf_cursor_show; [ -n "$hqf_keep" ] || rm -rf "$d"' EXIT; trap 'exit 130' HUP INT TERM
box=
set -- $(hyprctl cursorpos 2>/dev/null | tr -d ,)
if [ $# -eq 2 ]; then
    cx=$1; cy=$2
    while read -r n x y w h; do
        [ -n "$n" ] && [ "$cx" -ge "$x" ] && [ "$cx" -lt $((x + w)) ] && [ "$cy" -ge "$y" ] && [ "$cy" -lt $((y + h)) ] || continue
        x1=$((cx - 40 > x ? cx - 40 : x)); y1=$((cy - 40 > y ? cy - 40 : y))
        x2=$((cx + 72 < x + w ? cx + 72 : x + w)); y2=$((cy + 72 < y + h ? cy + 72 : y + h))
        box="$x1,$y1 $((x2 - x1))x$((y2 - y1))"
    done <<EOF
$hqf_mons
EOF
fi
hqf_grab() { p=; for o in ${outs}; do timeout 5 grim -t ppm -o "$o" "$d/$1-$o.ppm" & p="$p $!"; done; wait $p; }
bp=; [ -z "$box" ] || { timeout 2 grim -t ppm -g "$box" "$d/patch.ppm" & bp=$!; }
hqf_grab c; [ -z "$bp" ] || wait "$bp" || box=
hqf_cursor_hide
hqf_grab n
if [ -n "$box" ]; then
    timeout 2 grim -t ppm -g "$box" "$d/b1.ppm" && sleep 0.06 && timeout 2 grim -t ppm -g "$box" "$d/b2.ppm" \
        && cmp -s "$d/b1.ppm" "$d/b2.ppm" || box=
    rm -f "$d/b1.ppm" "$d/b2.ppm"
fi
hqf_cursor_show
for o in ${outs}; do [ -s "$d/c-$o.ppm" ] && [ -s "$d/n-$o.ppm" ] || exit 1; done
# Quickshell kills its children on exit, so the cleaner runs detached
setsid -f sh -c 'while kill -0 "$1" 2>/dev/null; do sleep 1; done; rm -rf "$2"' sh "$PPID" "$d" </dev/null >/dev/null 2>&1 && hqf_keep=1
echo "$d $(printf '%s' "$box" | tr ',x' '  ')"
`;
    }

    Process {
        id: stillProcess

        stdout: SplitParser {
            onRead: (line) => {
                const f = line.trim().split(/\s+/);
                const box = f.slice(1).map(Number);
                root.patchRect = box.length === 4 && box.every((v) => isFinite(v)) && box[2] > 0 && box[3] > 0 ? box : null;
                root.stillDir = f[0];
                root.stillsDone = true;
            }
        }
        onExited: (code) => {
            // Exit 0: the dir line is on its way through stdout
            if (code !== 0 && !root.stillsDone) {
                console.warn("qsshot: could not grab the stills; using screencopy");
                root.stillsDone = true;
            }
        }
    }

    Timer {
        id: readyWatchdog
        interval: 4000
        repeat: false
        onTriggered: {
            for (const w of overlayVariants.instances) {
                if (w && w.isReady) return;
            }
            console.error("HyprQuickFrame: screencopy never produced a frame; exiting.");
            Qt.quit();
        }
    }

    Theme {
        id: themeObj
    }

    // Region selection shared by all monitors, in global layout coordinates,
    // so a single drag can span several monitors.
    RegionSelection {
        id: regionSelection

        globalAnimations: root.theme.animations
        ratioW: root.ratioParts[0]
        ratioH: root.ratioParts[1]
    }

    Process {
        id: screenshotProcess

        running: false
        onExited: (code) => {
            if (code !== 0) {
                console.error("Screenshot pipeline failed with exit code:", code);
            } else if (root.theme.postSaveHook && root.lastSavedPath) {
                // Edit may end without a file (satty closed with Escape):
                // only run the hook if the screenshot was really written.
                // Exit 0: saved as asked. 3: saved as PNG (format fallback).
                savedFileCheck.command = ["sh", "-c", 'if [ -f "$1" ]; then exit 0; elif [ -f "$2" ]; then exit 3; else exit 1; fi', "sh", root.lastSavedPath, root.lastSavedBase + ".png"];
                savedFileCheck.running = true;
                return ;
            }
            Qt.quit();
        }

        stdout: SplitParser {
            onRead: (line) => {
                if (line === "hqf:captured") {
                    if (root.hideAfterCapture)
                        root.overlaysVisible = false;
                } else if (line.trim()) {
                    console.log(line);
                }
            }
        }

        stderr: StdioCollector {
            onStreamFinished: {
                if (this.text.trim())
                    console.warn(this.text);

            }
        }

    }

    Process {
        id: savedFileCheck

        running: false
        onExited: (code) => {
            if (code === 3)
                root.lastSavedPath = root.lastSavedBase + ".png";

            if (code === 0 || code === 3)
                root.runPostSaveHook();

            Qt.quit();
        }
    }

    Process {
        id: connectivityProcess

        command: ["sh", "-c", "timeout 5 kdeconnect-cli -l | grep 'reachable'"]
        onExited: (code) => {
            root.connectivityStatus = (code === 0 ? 1 : 2);
        }
    }

    // Which formats the local ImageMagick can write, for the picker.
    // `magick -list format` lines look like "     WEBP* rw+   WebP Image Format"
    // (ImageMagick 6 adds a module column: "     PNG* PNG       rw-   ...").
    Process {
        id: formatProbe

        running: true
        command: ["sh", "-c", "magick -list format 2>/dev/null || convert -list format 2>/dev/null"]

        stdout: StdioCollector {
            onStreamFinished: {
                const out = [];
                for (const line of this.text.split("\n")) {
                    const m = line.match(/^\s*([A-Za-z0-9-]+)\*?\s+(?:\S+\s+)?[r-]w[+-]\s/);
                    if (m)
                        out.push(m[1].toUpperCase());

                }
                root.writableFormats = out;
                if (!root.pickerCanWrite(root.pickerIndex))
                    root.pickerMove(1);

            }
        }

    }

    Variants {
        id: overlayVariants
        model: Quickshell.screens

        FreezeScreen {
            id: overlay

            required property var modelData
            property bool isFocused: modelData.name === root.activeScreenName
            // Settled place of the bar (target sizes, not the animating
            // ones): at [gui] barPosition, barMargin from that edge
            readonly property real barMargin: themeRef ? themeRef.bottomMargin : 60
            readonly property real barW: segmentedControl.targetMenuWidth
            readonly property real barH: segmentedControl.targetMenuHeight
            readonly property real barX: root.barPosition === "left" ? barMargin : root.barPosition === "right" ? width - barMargin - barW : (width - barW) / 2
            readonly property real barY: root.barPosition === "top" ? barMargin : root.barPosition === "bottom" ? height - barMargin - barH : (height - barH) / 2
            readonly property int togglesBefore: (root.editActive ? 1 : 0) + (root.lensActive ? 1 : 0)
            readonly property int togglesAfter: (root.tempActive ? 1 : 0) + (root.shareActive ? 1 : 0) + (root.uploadActive ? 1 : 0) + (root.ocrActive ? 1 : 0) + (root.translateActive ? 1 : 0)

            // Centre of the n-th action toggle before (left of / above) or
            // after (right of / below) the bar
            function toggleSlot(after, n) {
                const d = 15 + 22 + 54 * n;
                if (root.barVertical)
                    return Qt.point(barX + barW / 2, after ? barY + barH + d : barY - d);
                return Qt.point(after ? barX + barW + d : barX - d, barY + barH / 2);
            }

            // Centre of a tab on the bar, where its toggle flies from
            function tabSpot(m) {
                const c = segmentedControl.tabCenterX(m);
                return root.barVertical ? Qt.point(barX + barW / 2, barY + c) : Qt.point(barX + c, barY + barH / 2);
            }

            // Box around the bar, its toggles and the pills
            readonly property rect barCluster: {
                const ext = (n) => n ? 15 + 54 * n : 0;
                let l = barX, t = barY, r = barX + barW, b = barY + barH;
                if (root.barVertical) {
                    t -= ext(togglesBefore);
                    b += ext(togglesAfter);
                } else {
                    l -= ext(togglesBefore);
                    r += ext(togglesAfter);
                }
                if (pillRow.width > 0 && pillRow.height > 0) {
                    l = Math.min(l, pillRow.x);
                    t = Math.min(t, pillRow.y);
                    r = Math.max(r, pillRow.x + pillRow.width);
                    b = Math.max(b, pillRow.y + pillRow.height);
                }
                return Qt.rect(l, t, r - l, b - t);
            }

            // The bar, its pills and action toggles step aside while the
            // picked area (being dragged, or held by the editor) covers
            // them; [edit] showBar = false hides them the whole time editing
            readonly property bool barHidden: {
                if (root.editing && !root.theme.editShowBar)
                    return true;
                if (!(regionSelection.selecting || root.editing))
                    return false;
                const sel = regionSelection;
                if (sel.targetWidth <= 0 || sel.targetHeight <= 0)
                    return false;
                const ax = sel.targetX - modelData.x, ay = sel.targetY - modelData.y;
                const c = barCluster, m = 8;
                return ax < c.x + c.width + m && ax + sel.targetWidth > c.x - m && ay < c.y + c.height + m && ay + sel.targetHeight > c.y - m;
            }
            property var themeRef: root.theme
            property var hyprMonitor: {
                const monitors = Hyprland.monitors;
                const monitorsList = (typeof monitors.values === 'function') ? Array.from(monitors.values()) : (monitors.values || monitors);
                for (let i = 0; i < monitorsList.length; i++) {
                    const m = monitorsList[i];
                    if (m && m.name === modelData.name)
                        return m;
                }
                return null;
            }

            targetScreen: modelData
            freeze: root.theme.freeze
            stillWith: root.stillDir ? root.stillDir + "/c-" + modelData.name + ".ppm" : ""
            stillClean: root.stillDir ? root.stillDir + "/n-" + modelData.name + ".ppm" : ""
            // The cursor patch, only on the monitor it belongs to
            stillPatch: root.stillDir && root.patchRect && root.patchRect[0] >= modelData.x && root.patchRect[0] < modelData.x + modelData.width && root.patchRect[1] >= modelData.y && root.patchRect[1] < modelData.y + modelData.height ? root.stillDir + "/patch.ppm" : ""
            patchRect: root.patchRect ? Qt.rect(root.patchRect[0] - modelData.x, root.patchRect[1] - modelData.y, root.patchRect[2], root.patchRect[3]) : Qt.rect(0, 0, 0, 0)
            // Show: the patch if there is one, else the c- still
            showWith: root.showCursor && !root.patchRect
            showPatch: root.showCursor && !!root.patchRect
            useScreencopy: root.stillsDone && !root.stillDir
            // Hyprland's monitor data (positions) loads a moment after start
            extraReady: hyprMonitor !== null && hyprMonitor.lastIpcObject !== null && hyprMonitor.lastIpcObject.x !== undefined
            visible: root.overlaysVisible && root.stillsDone
            onIsReadyChanged: root.runInstantCapture()
            Component.onCompleted: {
                if (isFocused)
                    cursorPosProcess.running = true;
            }

            Process {
                id: cursorPosProcess

                command: ["hyprctl", "cursorpos", "-j"]
                running: false

                stdout: StdioCollector {
                    onStreamFinished: {
                        try {
                            const pos = JSON.parse(this.text.trim());
                            const monitorPos = Qt.point(pos.x - modelData.x, pos.y - modelData.y);
                            regionSelection.pointerX = pos.x;
                            regionSelection.pointerY = pos.y;
                            windowSelector.mouseX = monitorPos.x;
                            windowSelector.mouseY = monitorPos.y;
                        } catch (e) {
                            console.warn("Failed to parse cursorpos:", e);
                        }
                    }
                }

            }

            Shortcut {
                sequences: ["Escape", "q"]
                onActivated: {
                    if (root.formatPicking)
                        root.cancelPick();
                    else if (root.enginePicking)
                        root.cancelEngines();
                    else if (root.ratioPicking)
                        root.ratioPicking = false;
                    else if (root.editing && root.editTyping)
                        root.commitTyping();
                    else if (root.editing && root.editColourOpen)
                        root.editColourOpen = false;
                    else if (root.editing && (root.editSelected >= 0 || root.editGroup.length > 0))
                        root.pickEditShapes([]);
                    else if (root.editing)
                        root.leaveEdit(false);
                    else
                        Qt.quit();
                }
            }

            // "Save as" picker keys. Here, not in FormatPicker: keyboard focus
            // may be on another monitor's overlay than the one showing it.
            Shortcut {
                sequences: ["Left", "Backtab"]
                enabled: root.formatPicking
                onActivated: root.pickerMove(-1)
            }

            Shortcut {
                sequences: ["Right", "Tab"]
                enabled: root.formatPicking
                onActivated: root.pickerMove(1)
            }

            Shortcut {
                sequence: "Up"
                enabled: root.formatPicking
                onActivated: root.pickerMove(-root.pickerColumns)
            }

            Shortcut {
                sequence: "Down"
                enabled: root.formatPicking
                onActivated: root.pickerMove(root.pickerColumns)
            }

            // Engine picker keys (same reason as above)
            Shortcut {
                sequences: ["Up", "Backtab"]
                enabled: root.enginePicking
                onActivated: root.engineMove(-1)
            }

            Shortcut {
                sequences: ["Down", "Tab"]
                enabled: root.enginePicking
                onActivated: root.engineMove(1)
            }

            Shortcut {
                sequence: "Space"
                enabled: root.enginePicking
                onActivated: root.toggleEngine(root.engineIndex)
            }

            Shortcut {
                sequences: ["Return", "Enter"]
                enabled: root.enginePicking
                onActivated: root.confirmEngines()
            }

            // Ratio picker keys (same reason as above)
            Shortcut {
                sequences: ["Left", "Backtab"]
                enabled: root.ratioPicking
                onActivated: root.ratioMove(-1)
            }

            Shortcut {
                sequences: ["Right", "Tab"]
                enabled: root.ratioPicking
                onActivated: root.ratioMove(1)
            }

            Shortcut {
                sequence: "Up"
                enabled: root.ratioPicking
                onActivated: root.ratioMove(-root.ratioColumns)
            }

            Shortcut {
                sequence: "Down"
                enabled: root.ratioPicking
                onActivated: root.ratioMove(root.ratioColumns)
            }

            Shortcut {
                sequences: ["Return", "Enter", "Space"]
                enabled: root.ratioPicking
                onActivated: root.pickRatio(root.ratioIndex)
            }

            // Built-in editor keys (same reason as above). The bar and the
            // other keys stay on while editing; where a key is taken by both
            // (a, r), the editor wins.
            Shortcut {
                sequence: "v"
                enabled: root.editing && !root.picking
                onActivated: root.editTool = "select"
            }

            Shortcut {
                sequence: "a"
                enabled: root.editing && !root.picking
                onActivated: root.editTool = "arrow"
            }

            Shortcut {
                sequences: ["r", "b"]
                enabled: root.editing && !root.picking
                onActivated: root.editTool = "rect"
            }

            Shortcut {
                sequence: "d"
                enabled: root.editing && !root.picking
                onActivated: root.editTool = "brush"
            }

            Shortcut {
                sequence: "m"
                enabled: root.editing && !root.picking
                onActivated: root.editTool = "marker"
            }

            Shortcut {
                sequence: "h"
                enabled: root.editing && !root.picking
                onActivated: root.editTool = "highlight"
            }

            Shortcut {
                sequence: "e"
                enabled: root.editing && !root.picking
                onActivated: root.editTool = "eraser"
            }

            Shortcut {
                sequence: "c"
                enabled: root.editing && !root.picking
                onActivated: root.editTool = "ellipse"
            }

            Shortcut {
                sequence: "l"
                enabled: root.editing && !root.picking
                onActivated: root.editTool = "line"
            }

            Shortcut {
                sequence: "t"
                enabled: root.editing && !root.picking
                onActivated: root.editTool = "text"
            }

            Shortcut {
                sequences: ["Delete", "Backspace"]
                enabled: root.editing && !root.picking && (root.editSelected >= 0 || root.editGroup.length > 0)
                onActivated: root.deleteSelectedOp()
            }

            Shortcut {
                sequence: StandardKey.Undo
                enabled: root.editing && !root.picking
                onActivated: root.undoEdit()
            }

            Shortcut {
                sequences: ["ctrl + shift + Z", "ctrl + Y"]
                enabled: root.editing && !root.picking
                onActivated: root.redoEdit()
            }

            // Not while the colour panel is open: Enter there sets the hex code
            Shortcut {
                sequences: ["Return", "Enter"]
                enabled: root.editing && !root.picking && !root.editColourOpen && !root.editTyping
                onActivated: root.finishEdit()
            }

            Shortcut {
                sequence: "shift + R"
                enabled: !root.capturing && !root.picking && root.shown("ratio")
                onActivated: root.openRatios()
            }

            Shortcut {
                sequence: "shift + L"
                enabled: !root.capturing && !root.picking && root.shown("lens")
                onActivated: root.openEngines()
            }

            Shortcut {
                sequences: ["Return", "Enter", "Space"]
                enabled: root.formatPicking
                onActivated: root.pickFormat(root.pickerIndex)
            }

            Shortcut {
                sequence: "r"
                enabled: !root.capturing && !root.picking && !root.editing
                onActivated: root.mode = "region"
            }

            Shortcut {
                sequence: "w"
                enabled: !root.capturing && !root.picking
                onActivated: root.mode = "window"
            }

            Shortcut {
                sequence: "s"
                enabled: !root.capturing && !root.picking && root.shown("screen")
                onActivated: {
                    let targetMon = overlay.modelData;
                    if (root.activeScreenName && root.activeScreenName !== targetMon.name) {
                        const screens = Quickshell.screens;
                        for (let i = 0; i < screens.length; i++) {
                            if (screens[i].name === root.activeScreenName) {
                                targetMon = screens[i];
                                break;
                            }
                        }
                    }
                    root.saveScreenshot(0, 0, targetMon.width, targetMon.height, targetMon.name);
                }
            }

            Shortcut {
                sequence: "a"
                enabled: !root.capturing && !root.picking && !root.editing && root.shown("all")
                onActivated: root.captureAllCombined()
            }

            Shortcut {
                sequence: "shift + A"
                enabled: !root.capturing && !root.picking && root.shown("all-separate")
                onActivated: root.captureAllSeparate()
            }

            Shortcut {
                sequence: "e"
                // The editor's Eraser key wins while editing
                enabled: !root.capturing && !root.picking && !root.editing
                onActivated: root.editActive = !root.editActive
            }

            Shortcut {
                sequence: "t"
                // While editing, t picks the Text tool
                enabled: !root.capturing && !root.picking && !root.editing
                onActivated: root.tempActive = !root.tempActive
            }

            Shortcut {
                sequence: "u"
                enabled: !root.capturing && !root.picking && root.shown("upload")
                onActivated: root.uploadActive = !root.uploadActive
            }

            Shortcut {
                sequence: "k"
                enabled: !root.capturing && !root.picking && root.shown("share")
                onActivated: {
                    root.shareActive = !root.shareActive;
                    if (root.shareActive && !connectivityProcess.running && root.connectivityStatus !== 0)
                        connectivityProcess.running = true;

                }
            }

            Shortcut {
                sequence: "l"
                // While editing, l picks the Line tool
                enabled: !root.capturing && !root.picking && !root.editing && root.shown("lens")
                onActivated: root.lensActive = !root.lensActive
            }

            Shortcut {
                sequence: "o"
                enabled: !root.capturing && !root.picking && root.shown("ocr")
                onActivated: root.ocrActive = !root.ocrActive
            }

            Shortcut {
                sequence: "y"
                enabled: !root.capturing && !root.picking && root.shown("translate")
                onActivated: root.translateActive = !root.translateActive
            }

            Shortcut {
                sequence: "f"
                enabled: !root.capturing && !root.picking && root.shown("type")
                onActivated: root.openPicker()
            }

            Shortcut {
                sequence: "c"
                // The editor's Circle key wins while editing
                enabled: !root.capturing && !root.picking && !root.editing && root.shown("clipboard")
                onActivated: root.cycleClipboard()
            }

            Shortcut {
                sequence: "m"
                // The editor's Marker key wins while editing
                enabled: !root.capturing && !root.picking && !root.editing && root.shown("metadata")
                onActivated: root.toggleStrip()
            }

            Shortcut {
                sequence: "p"
                enabled: !root.capturing && !root.picking && root.shown("cursor")
                onActivated: root.toggleCursor()
            }

            Shortcut {
                sequence: "x"
                enabled: !root.capturing && !root.picking && root.shown("upscale")
                onActivated: root.cycleUpscale()
            }

            Shortcut {
                sequence: "n"
                enabled: !root.capturing && !root.picking && root.shown("name")
                onActivated: root.toggleName()
            }

            RegionSelector {
                id: regionSelector

                // Also while editing: it draws the edited area, and a drag
                // outside the area (passed down by EditLayer) picks a new one
                visible: (root.mode === "region" || root.editing) && overlay.isReady && !root.capturing
                // The picker is up on one monitor: no new selection on the others
                enabled: !root.picking
                showGuides: !root.editing
                holdLabel: root.editing
                anchors.fill: parent
                selection: regionSelection
                // Lens/share send the capture away (and ocr replaces the clipboard):
                // a stray click must not capture the whole monitor then
                minSize: theme.regionMinSize
                requireDrag: !theme.regionClickCapture || root.lensActive || root.shareActive || root.uploadActive || root.ocrActive
                offsetX: overlay.modelData.x
                offsetY: overlay.modelData.y
                dimOpacity: overlay.themeRef.dimOpacity
                labelAccent: overlay.themeRef.accent
                labelGradient: root.sizeGradient
                labelColor: theme.regionSizeColor
                labelGradientSpeed: root.sizeGradientSpeed
                borderRadius: overlay.themeRef.borderRadius
                outlineThickness: overlay.themeRef.outlineThickness
                onRegionSelected: (x, y, width, height) => {
                    root.saveScreenshot(x, y, width, height, overlay.modelData.name);
                }
                onGlobalRegionSelected: (x, y, width, height) => {
                    root.saveScreenshot(x, y, width, height, "*");
                }
            }

            WindowSelector {
                id: windowSelector

                visible: root.mode === "window" && !root.capturing && !root.editing
                // The picker is up on one monitor: no new selection on the others
                enabled: !root.picking
                anchors.fill: parent
                monitor: overlay.hyprMonitor
                dimOpacity: overlay.themeRef.dimOpacity
                borderRadius: overlay.themeRef.borderRadius
                outlineThickness: overlay.themeRef.outlineThickness
                animateSelection: overlay.themeRef.animations
                // Start on the window under the pointer, not at the last spot
                onVisibleChanged: {
                    if (visible)
                        snapTo(regionSelection.pointerX - overlay.modelData.x, regionSelection.pointerY - overlay.modelData.y);

                }
                onRegionSelected: (x, y, width, height) => {
                    root.saveScreenshot(x, y, width, height, overlay.modelData.name);
                }
            }

            // Under the bar and its pills (z 1 and 2), which stay usable
            EditLayer {
                anchors.fill: parent
                visible: root.editing && overlay.isReady && !root.capturing
                enabled: !root.picking
                area: root.editArea
                ops: root.editOps
                current: root.editCurrent
                tool: root.editTool
                selected: root.editSelected
                canUndo: root.editPast.length > 0
                canRedo: root.editFuture.length > 0
                // Keep the toolbar clear of the bar and the pill row
                // Keep the editor's toolbar off the bar's side of the screen
                bottomReserve: segmentedControl.visible && root.barPosition === "bottom" ? overlay.height - overlay.barCluster.y : 0
                topReserve: segmentedControl.visible && root.barPosition === "top" ? overlay.barCluster.y + overlay.barCluster.height : 0
                leftReserve: segmentedControl.visible && root.barPosition === "left" ? overlay.barCluster.x + overlay.barCluster.width : 0
                rightReserve: segmentedControl.visible && root.barPosition === "right" ? overlay.width - overlay.barCluster.x : 0
                labelSpace: regionSelector.labelSpace
                typing: root.editTyping
                textSize: overlay.themeRef.editTextSize
                textFont: overlay.themeRef.editFont
                markerSize: overlay.themeRef.editMarkerSize
                highlightHeight: overlay.themeRef.editHighlightHeight
                smoothPasses: overlay.themeRef.editSmooth
                straighten: overlay.themeRef.editStraighten
                highlightOpacity: overlay.themeRef.editHighlightOpacity
                style: root.editStyle
                strokeWidth: overlay.themeRef.editWidth
                radius: overlay.themeRef.editRadius
                blurStrength: overlay.themeRef.editBlur
                swatches: overlay.themeRef.editPalette
                colourOpen: root.editColourOpen
                backdrop: overlay.backdrop
                offsetX: overlay.modelData.x
                offsetY: overlay.modelData.y
                theme: overlay.themeRef
                onDrawing: (op) => root.editCurrent = op
                onDrawn: (op) => {
                    root.editCurrent = null;
                    root.addEditOp(op);
                }
                onLeave: (keepBox) => root.leaveEdit(keepBox)
                minSize: theme.regionMinSize
                reselecting: root.editReselecting
                canReselect: root.mode === "region"
                onReselect: (phase, x, y) => root.editReselect(phase, x, y, regionSelector)
                onToolPicked: (t) => root.editTool = t
                onPicked: (i) => root.pickEditShapes(i >= 0 ? [i] : [])
                onGroupPicked: (list) => root.pickEditShapes(list)
                onShapeToggled: (i) => root.toggleEditShape(i)
                group: root.editGroup
                onChangeStarted: root.pushEditHistory()
                onOpChanged: (i, op) => root.setEditOp(i, op)
                onErased: (i) => {
                    root.editOps = root.editOps.filter((_, k) => k !== i);
                    root.editSelected = -1;
                    root.editGroup = [];
                }
                onUndo: root.undoEdit()
                onRedo: root.redoEdit()
                onDone: root.finishEdit()
                onStyleEdited: (key, value, newStep) => root.setEditStyle(key, value, newStep)
                onColourToggled: (open) => root.editColourOpen = open
                onTypeAt: (index, x, y) => root.startTyping(index, x, y)
                onTypedText: (text) => root.typedText(text)
                onTypedOp: (op) => root.editTypingOp = op
                onTypingDone: root.commitTyping()
            }

            ControlBar {
                // Above the pill row (File type, Clipboard, Metadata), so
                // this control's hover tip is drawn over the pills
                z: 2
                id: segmentedControl

                visible: overlay.isFocused && overlay.isReady && !root.capturing && !root.picking && !overlay.barHidden
                modes: root.modes
                actions: root.actions
                mode: root.mode
                tempActive: root.tempActive
                editActive: root.editActive
                shareActive: root.shareActive
                uploadActive: root.uploadActive
                lensActive: root.lensActive
                ocrActive: root.ocrActive
                translateActive: root.translateActive
                theme: overlay.themeRef
                vertical: root.barVertical
                tipSide: root.tipSide
                anchors.horizontalCenter: root.barVertical ? undefined : parent.horizontalCenter
                anchors.verticalCenter: root.barVertical ? parent.verticalCenter : undefined
                anchors.bottom: root.barPosition === "bottom" ? parent.bottom : undefined
                anchors.top: root.barPosition === "top" ? parent.top : undefined
                anchors.left: root.barPosition === "left" ? parent.left : undefined
                anchors.right: root.barPosition === "right" ? parent.right : undefined
                anchors.bottomMargin: overlay.barMargin
                anchors.topMargin: overlay.barMargin
                anchors.leftMargin: overlay.barMargin
                anchors.rightMargin: overlay.barMargin
                onModeSelected: (m) => {
                    if (!root.capturing)
                        root.mode = m;

                }
                onTempToggled: {
                    if (!root.capturing)
                        root.tempActive = true;

                }
                onEditToggled: {
                    if (!root.capturing)
                        root.editActive = true;

                }
                onLensToggled: {
                    if (!root.capturing)
                        root.lensActive = true;

                }
                onOcrToggled: {
                    if (!root.capturing)
                        root.ocrActive = true;

                }
                onTranslateToggled: {
                    if (!root.capturing)
                        root.translateActive = true;

                }
                onUploadToggled: {
                    if (!root.capturing)
                        root.uploadActive = true;

                }
                onShareToggled: {
                    if (root.capturing)
                        return ;

                    root.shareActive = true;
                    if (!connectivityProcess.running && root.connectivityStatus !== 0)
                        connectivityProcess.running = true;

                }
                onActionTriggered: (action) => {
                    if (root.capturing)
                        return ;

                    if (action === "screen")
                        root.saveScreenshot(0, 0, overlay.modelData.width, overlay.modelData.height, overlay.modelData.name);
                    else if (action === "allCombined")
                        root.captureAllCombined();
                    else if (action === "allSeparate")
                        root.captureAllSeparate();
                }
            }

            QuickToggle {
                // Above the pill row (File type, Clipboard, Metadata), so
                // this control's hover tip is drawn over the pills
                z: 2
                id: editToggleButton

                tipTheme: overlay.themeRef
                tipTitle: "Edit"
                tipKey: "E"
                tipText: root.inlineEdit ? "The picked area stays up to draw arrows and boxes on. Enter captures it. Click to turn off." : "Each capture opens in " + (overlay.themeRef.annotationTool === "gradia" ? "gradia" : "satty") + " first. Copy or save there to keep it. Click to turn off."

                visible: overlay.isFocused && !root.capturing && !root.picking && !overlay.barHidden
                active: root.editActive
                icon: "" // "󰏫"
                imageSource: Qt.resolvedUrl("assets/icons/edit.svg")
                iconColor: overlay.themeRef.toggleEdit
                backgroundColor: overlay.themeRef.toggleBackground
                shadowColor: overlay.themeRef.toggleShadow
                borderColor: overlay.themeRef.barBorder
                borderWidth: 1
                targetX: overlay.toggleSlot(false, 0).x - width / 2
                targetY: overlay.toggleSlot(false, 0).y
                sourceX: root.barVertical ? targetX : overlay.tabSpot("edit").x - width / 2
                sourceY: root.barVertical ? overlay.tabSpot("edit").y : -1
                tipSide: root.tipSide
                onClicked: root.editActive = false
            }

            QuickToggle {
                // Above the pill row (File type, Clipboard, Metadata), so
                // this control's hover tip is drawn over the pills
                z: 2
                id: lensToggleButton

                tipTheme: overlay.themeRef
                tipTitle: "Image search"
                tipKey: "L"
                tipText: "Opens " + root.searchEngines.map((id) => root.engineById(id).name).join(", ") + " in your browser with the capture on the clipboard; press Ctrl+V in each. shift + L picks the engines. Click to turn off."

                visible: overlay.isFocused && !root.capturing && !root.picking && !overlay.barHidden
                active: root.lensActive
                icon: ""
                imageSource: Qt.resolvedUrl("assets/icons/lens.svg")
                iconColor: overlay.themeRef.toggleLens
                backgroundColor: overlay.themeRef.toggleBackground
                shadowColor: overlay.themeRef.toggleShadow
                borderColor: overlay.themeRef.barBorder
                borderWidth: 1
                targetX: overlay.toggleSlot(false, (root.editActive ? 1 : 0)).x - width / 2
                targetY: overlay.toggleSlot(false, (root.editActive ? 1 : 0)).y
                sourceX: root.barVertical ? targetX : overlay.tabSpot("lens").x - width / 2
                sourceY: root.barVertical ? overlay.tabSpot("lens").y : -1
                tipSide: root.tipSide
                onClicked: root.lensActive = false
            }

            QuickToggle {
                // Above the pill row (File type, Clipboard, Metadata), so
                // this control's hover tip is drawn over the pills
                z: 2
                id: tempToggleButton

                tipTheme: overlay.themeRef
                tipTitle: "Temp"
                tipKey: "T"
                tipText: "Copy only: nothing is kept in ~/Pictures. Click to turn off."

                visible: overlay.isFocused && !root.capturing && !root.picking && !overlay.barHidden
                active: root.tempActive
                icon: "" // "󰏫"
                imageSource: Qt.resolvedUrl("assets/icons/temp.svg")
                iconColor: overlay.themeRef.toggleTemp
                backgroundColor: overlay.themeRef.toggleBackground
                shadowColor: overlay.themeRef.toggleShadow
                borderColor: overlay.themeRef.barBorder
                borderWidth: 1
                targetX: overlay.toggleSlot(true, 0).x - width / 2
                targetY: overlay.toggleSlot(true, 0).y
                sourceX: root.barVertical ? targetX : overlay.tabSpot("temp").x - width / 2
                sourceY: root.barVertical ? overlay.tabSpot("temp").y : -1
                tipSide: root.tipSide
                onClicked: root.tempActive = false
            }

            QuickToggle {
                // Above the pill row (File type, Clipboard, Metadata), so
                // this control's hover tip is drawn over the pills
                z: 2
                id: shareToggleButton

                tipTheme: overlay.themeRef
                tipTitle: root.connectivityStatus === 1 ? "Share: phone connected" : (root.connectivityStatus === 2 ? "Share: no phone found" : "Share: looking for phone…")
                tipKey: "K"
                tipText: "Sends each capture to your phone with KDE Connect." + (root.connectivityStatus === 2 ? " No reachable device right now." : "") + " Click to turn off."

                visible: overlay.isFocused && !root.capturing && !root.picking && !overlay.barHidden
                active: root.shareActive
                icon: ""
                imageSource: root.connectivityStatus === 2 ? Qt.resolvedUrl("assets/icons/share-error.svg") : Qt.resolvedUrl("assets/icons/share.svg")
                iconColor: {
                    if (root.connectivityStatus === 1)
                        return overlay.themeRef.shareConnected;

                    if (root.connectivityStatus === 2)
                        return overlay.themeRef.shareErrorIcon;

                    return overlay.themeRef.sharePending;
                }
                backgroundColor: root.connectivityStatus === 2 ? overlay.themeRef.shareErrorBackground : overlay.themeRef.toggleBackground
                shadowColor: overlay.themeRef.toggleShadow
                borderColor: overlay.themeRef.barBorder
                borderWidth: 1
                pulse: root.connectivityStatus === 0
                targetX: overlay.toggleSlot(true, (root.tempActive ? 1 : 0)).x - width / 2
                targetY: overlay.toggleSlot(true, (root.tempActive ? 1 : 0)).y
                sourceX: root.barVertical ? targetX : overlay.tabSpot("share").x - width / 2
                sourceY: root.barVertical ? overlay.tabSpot("share").y : -1
                tipSide: root.tipSide
                onClicked: root.shareActive = false
            }

            QuickToggle {
                // Above the pill row (Name, Type, ...), so this control's
                // hover tip is drawn over the pills
                z: 2
                id: uploadToggleButton

                tipTheme: overlay.themeRef
                tipTitle: "Upload (link expires in " + root.uploadExpiry + ")"
                tipKey: "U"
                tipText: "Uploads each capture to " + (overlay.themeRef.uploadUrl ? overlay.themeRef.uploadUrl.replace(/^https?:\/\/([^\/]+).*$/, "$1") : "Litterbox") + " and copies the link. Anyone with the link can see it. Click to turn off."

                visible: overlay.isFocused && !root.capturing && !root.picking && !overlay.barHidden
                active: root.uploadActive
                icon: ""
                imageSource: Qt.resolvedUrl("assets/icons/upload.svg")
                iconColor: overlay.themeRef.toggleUpload
                backgroundColor: overlay.themeRef.toggleBackground
                shadowColor: overlay.themeRef.toggleShadow
                borderColor: overlay.themeRef.barBorder
                borderWidth: 1
                targetX: overlay.toggleSlot(true, (root.tempActive ? 1 : 0) + (root.shareActive ? 1 : 0)).x - width / 2
                targetY: overlay.toggleSlot(true, (root.tempActive ? 1 : 0) + (root.shareActive ? 1 : 0)).y
                sourceX: root.barVertical ? targetX : overlay.tabSpot("upload").x - width / 2
                sourceY: root.barVertical ? overlay.tabSpot("upload").y : -1
                tipSide: root.tipSide
                onClicked: root.uploadActive = false
            }

            QuickToggle {
                // Above the pill row (File type, Clipboard, Metadata), so
                // this control's hover tip is drawn over the pills
                z: 2
                id: ocrToggleButton

                tipTheme: overlay.themeRef
                tipTitle: "OCR"
                tipKey: "O"
                tipText: "Copies the text in the capture to the clipboard (" + (overlay.themeRef.ocrModel || "deepseek-ocr:3b") + "). Click to turn off."

                visible: overlay.isFocused && !root.capturing && !root.picking && !overlay.barHidden
                active: root.ocrActive
                icon: ""
                imageSource: Qt.resolvedUrl("assets/icons/ocr.svg")
                iconColor: overlay.themeRef.toggleOcr
                backgroundColor: overlay.themeRef.toggleBackground
                shadowColor: overlay.themeRef.toggleShadow
                borderColor: overlay.themeRef.barBorder
                borderWidth: 1
                targetX: overlay.toggleSlot(true, (root.tempActive ? 1 : 0) + (root.shareActive ? 1 : 0) + (root.uploadActive ? 1 : 0)).x - width / 2
                targetY: overlay.toggleSlot(true, (root.tempActive ? 1 : 0) + (root.shareActive ? 1 : 0) + (root.uploadActive ? 1 : 0)).y
                sourceX: root.barVertical ? targetX : overlay.tabSpot("ocr").x - width / 2
                sourceY: root.barVertical ? overlay.tabSpot("ocr").y : -1
                tipSide: root.tipSide
                onClicked: root.ocrActive = false
            }

            QuickToggle {
                // Above the pill row, so this control's hover tip is drawn over the pills
                z: 2
                id: translateToggleButton

                tipTheme: overlay.themeRef
                tipTitle: "Translate"
                tipKey: "Y"
                tipText: "Opens the OCR text in " + root.translateSites[root.translateSite] + " (to " + root.translateLanguage + "). Click to turn off."

                visible: overlay.isFocused && !root.capturing && !root.picking && !overlay.barHidden
                active: root.translateActive
                icon: ""
                imageSource: Qt.resolvedUrl("assets/icons/translate.svg")
                iconColor: overlay.themeRef.toggleTranslate
                backgroundColor: overlay.themeRef.toggleBackground
                shadowColor: overlay.themeRef.toggleShadow
                borderColor: overlay.themeRef.barBorder
                borderWidth: 1
                targetX: overlay.toggleSlot(true, (root.tempActive ? 1 : 0) + (root.shareActive ? 1 : 0) + (root.uploadActive ? 1 : 0) + (root.ocrActive ? 1 : 0)).x - width / 2
                targetY: overlay.toggleSlot(true, (root.tempActive ? 1 : 0) + (root.shareActive ? 1 : 0) + (root.uploadActive ? 1 : 0) + (root.ocrActive ? 1 : 0)).y
                sourceX: root.barVertical ? targetX : overlay.tabSpot("translate").x - width / 2
                sourceY: root.barVertical ? overlay.tabSpot("translate").y : -1
                tipSide: root.tipSide
                onClicked: root.translateActive = false
            }

            Grid {
                // Below the bar and the action toggles: their hover tips
                // open over this row and must stay readable. On the side
                // of the bar facing the middle of the screen; a column
                // beside an upright bar.
                id: pillRow
                z: 1
                visible: overlay.isFocused && overlay.isReady && !root.capturing && !root.picking && !overlay.barHidden
                spacing: 10
                rows: root.barVertical ? -1 : 1
                columns: root.barVertical ? 1 : -1
                horizontalItemAlignment: root.barPosition === "right" ? Grid.AlignRight : Grid.AlignLeft
                anchors.horizontalCenter: root.barVertical ? undefined : segmentedControl.horizontalCenter
                anchors.verticalCenter: root.barVertical ? segmentedControl.verticalCenter : undefined
                anchors.bottom: root.barPosition === "bottom" ? segmentedControl.top : undefined
                anchors.top: root.barPosition === "top" ? segmentedControl.bottom : undefined
                anchors.left: root.barPosition === "left" ? segmentedControl.right : undefined
                anchors.right: root.barPosition === "right" ? segmentedControl.left : undefined
                anchors.bottomMargin: 12
                anchors.topMargin: 12
                anchors.leftMargin: 12
                anchors.rightMargin: 12

                FileTypeButton {
                    tipSide: root.tipSide
                    visible: root.shown("name")
                    theme: overlay.themeRef
                    title: "Name"
                    label: root.randomName ? "Random" : "Date"
                    tipKey: "N"
                    tipDescription: "Random gives the file a random name (saved, on the clipboard and as a path) instead of screenshot-<date and time>, so the name gives nothing away. Click to switch; the default comes from config.toml."
                    onClicked: root.toggleName()
                }

                FileTypeButton {
                    tipSide: root.tipSide
                    visible: root.shown("type")
                    theme: overlay.themeRef
                    label: root.askFormat && !root.chosenFormat ? "Ask" : root.formatExt(root.saveFormat).toUpperCase()
                    onClicked: root.openPicker()
                }

                FileTypeButton {
                    tipSide: root.tipSide
                    visible: root.shown("clipboard")
                    theme: overlay.themeRef
                    title: "Clipboard"
                    label: root.copyPath ? "Path" : root.copyNone ? "None" : root.copyLink ? "Link" : root.copyText ? "Text" : "Image"
                    tipKey: "C"
                    tipDescription: "Copy the image, the file's path as text, the upload's link (with Upload on), the OCR text (with OCR on), or nothing (save only; not with Temp or Lens). With Temp and Path the file is kept in /tmp. Click to switch; the default comes from config.toml."
                    onClicked: root.cycleClipboard()
                }

                FileTypeButton {
                    tipSide: root.tipSide
                    visible: root.shown("metadata")
                    theme: overlay.themeRef
                    title: "Metadata"
                    label: root.stripMetadata ? "Strip" : "Keep"
                    tipKey: "M"
                    tipDescription: "Strip removes hidden data (EXIF, XMP, comments, dates) from the saved, copied, shared and searched image. Keep leaves it. Click to switch; the default comes from config.toml."
                    onClicked: root.toggleStrip()
                }

                FileTypeButton {
                    tipSide: root.tipSide
                    visible: root.shown("upscale")
                    theme: overlay.themeRef
                    title: "Upscale"
                    label: root.upscaleMode === "auto" ? "Auto" : root.upscaleMode === "always" ? "On" : "Off"
                    tipKey: "X"
                    tipDescription: "Make the screenshot bigger and sharper with Upscayl's AI upscaler. Auto does it only for small images, On for every one. The model guesses detail, so check text that matters. Click to switch; the default comes from config.toml."
                    onClicked: root.cycleUpscale()
                }

                FileTypeButton {
                    tipSide: root.tipSide
                    visible: root.shown("cursor")
                    theme: overlay.themeRef
                    title: "Cursor"
                    label: root.showCursor ? "Show" : "Hide"
                    tipKey: "P"
                    tipDescription: "Show keeps the mouse cursor in the screenshot. Hide makes it invisible for a moment while the screenshot is taken. A cursor that a game draws itself stays. Click to switch; the default comes from config.toml."
                    onClicked: root.toggleCursor()
                }

                FileTypeButton {
                    tipSide: root.tipSide
                    visible: root.mode === "region" && root.shown("ratio")
                    theme: overlay.themeRef
                    title: "Ratio"
                    label: root.regionRatio === "free" ? "Free" : root.regionRatio
                    tipKey: "shift + R"
                    tipDescription: "Lock the region to an aspect ratio (16:9, 9:16, 1:1, ...) or leave it Free. A click without a drag takes the biggest box of that ratio, centred. Click to pick; the default comes from config.toml."
                    onClicked: root.openRatios()
                }

                FileTypeButton {
                    tipSide: root.tipSide
                    visible: root.lensActive
                    theme: overlay.themeRef
                    title: "Search"
                    label: root.enginesLabel()
                    tipKey: "shift + L"
                    tipDescription: "Which image search engines the Lens action opens. Click to pick any number of them. The default comes from config.toml."
                    onClicked: root.openEngines()
                }

                FileTypeButton {
                    tipSide: root.tipSide
                    visible: root.uploadActive && root.shown("upload")
                    theme: overlay.themeRef
                    title: "Keep"
                    label: root.uploadExpiry
                    tipDescription: "How long the upload's link works: 1h, 12h, 24h or 72h. Click to switch; the default comes from config.toml."
                    onClicked: root.cycleExpiry()
                }

            }

            EnginePicker {
                anchors.fill: parent
                z: 100
                visible: root.enginePicking && overlay.isFocused
                theme: overlay.themeRef
                engines: root.searchEngineList
                byLink: root.uploadActive
                selected: root.enginePending
                index: root.engineIndex
                onHovered: (i) => {
                    root.engineIndex = i;
                }
                onToggled: (i) => {
                    root.engineIndex = i;
                    root.toggleEngine(i);
                }
                onDone: root.confirmEngines()
                onCancelled: root.cancelEngines()
            }

            FormatPicker {
                anchors.fill: parent
                z: 100
                visible: root.formatPicking && overlay.isFocused
                title: root.pendingCapture ? "Save as" : "File type for this screenshot"
                theme: overlay.themeRef
                formats: root.pickerFormats
                writable: root.writableFormats
                columns: root.pickerColumns
                index: root.pickerIndex
                onHovered: (i) => {
                    root.pickerIndex = i;
                }
                onChosen: (i) => {
                    root.pickFormat(i);
                }
                onCancelled: root.cancelPick()
            }

            FormatPicker {
                anchors.fill: parent
                z: 100
                visible: root.ratioPicking && overlay.isFocused
                title: "Aspect ratio for the region"
                hint: "Enter to choose · Esc or right-click to close · any W:H in config.toml or --ratio"
                theme: overlay.themeRef
                formats: root.ratioPresets.map((r) => r === "free" ? "Free" : r)
                columns: root.ratioColumns
                index: root.ratioIndex
                onHovered: (i) => {
                    root.ratioIndex = i;
                }
                onChosen: (i) => {
                    root.pickRatio(i);
                }
                onCancelled: root.ratioPicking = false
            }

            // Pointer tracking for the whole overlay. Attached to the window's
            // content item (the parent of everything), NOT a full-screen item on
            // top: on Qt 6 an item on top with a HoverHandler swallows hover, so
            // the bar's buttons would only notice the mouse on click.
            HoverHandler {
                parent: overlay.contentItem
                // Frozen while picking, so the picker stays on its monitor
                enabled: !root.capturing && !root.picking
                onPointChanged: {
                    root.activeScreenName = overlay.modelData.name;
                    // Kept in every mode: window mode starts from it, and the
                    // crosshair is in place when going back to region mode
                    if (!regionSelector.pressed) {
                        // global, so every monitor's crosshair follows
                        regionSelection.pointerX = point.position.x + overlay.modelData.x;
                        regionSelection.pointerY = point.position.y + overlay.modelData.y;
                    }
                    if (root.mode === "window" && !windowSelector.pressed) {
                        windowSelector.mouseX = point.position.x;
                        windowSelector.mouseY = point.position.y;
                    }
                }
            }

        }

    }

}

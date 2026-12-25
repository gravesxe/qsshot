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

    // A per-run setting from QSS_NAME, or its old HQF_NAME (before the
    // rename); old keybinds keep working.
    function qssEnv(name) {
        return Quickshell.env("QSS_" + name) || Quickshell.env("HQF_" + name);
    }

    property var hyprlandMonitor: Hyprland.focusedMonitor
    property string activeScreenName: hyprlandMonitor ? hyprlandMonitor.name : (Quickshell.screens.length > 0 ? Quickshell.screens[0].name : "")
    property string mode: ["region", "window"].indexOf(root.qssEnv("MODE")) !== -1 ? root.qssEnv("MODE") : "region"
    // QSS_MODE=screen|allCombined|allSeparate captures straight away, with no
    // click needed. Any actions from QSS_ACTION still apply. The overlay opens
    // in region mode underneath, which is never seen.
    readonly property string instantCapture: ["screen", "allCombined", "allSeparate"].indexOf(root.qssEnv("MODE")) !== -1 ? root.qssEnv("MODE") : ""
    property bool instantFired: false
    // GUI items [gui] hide can remove (with their keys). Region, Window, Edit
    // and Temp always stay. Command-line flags still work for hidden ones.
    readonly property var hideableItems: ["lens", "share", "upload", "ocr", "translate", "screen", "all", "all-separate", "name", "type", "clipboard", "metadata", "upscale", "cursor", "ratio"]
    readonly property var hiddenItems: {
        const v = theme.guiHide;
        const want = (Array.isArray(v) ? v.map(String) : String(v || "").split(/[\s,+]+/)).map((e) => e.trim().toLowerCase()).filter((e) => e.length > 0);
        for (const e of want) {
            if (hideableItems.indexOf(e) === -1)
                console.warn("qsshot: [gui] hide: can't hide", e);
        }
        return want.filter((e) => hideableItems.indexOf(e) !== -1);
    }
    function shown(id) {
        return hiddenItems.indexOf(id) === -1;
    }
    readonly property var modes: ["lens", "edit", "region", "window", "temp", "share", "upload", "ocr", "translate"].filter((m) => shown(m))
    // One-shot capture buttons shown in the ControlBar (after "window").
    readonly property var actions: [["screen", "screen"], ["allCombined", "all"], ["allSeparate", "all-separate"]].filter((a) => shown(a[1])).map((a) => a[0])
    // QSS_ACTION accepts one action or several separated by commas, "+" or
    // spaces, e.g. QSS_ACTION=edit,temp or QSS_ACTION="edit temp share".
    readonly property var envActions: String(root.qssEnv("ACTION") || "").toLowerCase().split(/[\s,+]+/).filter((a) => a.length > 0)
    property bool tempActive: envActions.indexOf("temp") !== -1
    property bool editActive: envActions.indexOf("edit") !== -1
    // Built-in editor (annotationTool = "builtin"): with Edit on, the picked
    // area stays up to draw on (components/EditLayer.qml). Drawing inside it
    // adds a shape, a drag outside picks a new area, Enter captures.
    // qss-edit (scripts/edit.rs) burns the shapes in after capture and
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
        "brushRound": chosenEditStyle.brushRound ?? theme.editRoundShapes.indexOf("brush") !== -1,
        "boxRound": chosenEditStyle.boxRound ?? theme.editRoundShapes.indexOf("box") !== -1,
        "boxStyle": chosenEditStyle.boxStyle ?? theme.editBox,
        "textFill": chosenEditStyle.textFill ?? theme.editTextBackground,
        "highlightLine": chosenEditStyle.highlightLine ?? theme.editHighlight === "line",
        "circleFill": chosenEditStyle.circleFill ?? theme.editCircle === "fill",
        // Eraser: "stroke" (whole shapes) or "pixels" (a real eraser, tip
        // "circle" or "box", eraserSize px)
        "eraserMode": chosenEditStyle.eraserMode ?? theme.editEraser,
        "eraserShape": chosenEditStyle.eraserShape ?? theme.editEraserShape,
        "eraserSize": chosenEditStyle.eraserSize ?? theme.editEraserSize,
        // Sizes in pixels: line width per tool, blur strength, font size,
        // marker diameter, highlight band height (the Size pill)
        "arrowSize": chosenEditStyle.arrowSize ?? theme.editArrowWidth,
        "lineSize": chosenEditStyle.lineSize ?? theme.editLineWidth,
        "boxSize": chosenEditStyle.boxSize ?? theme.editBoxWidth,
        "circleSize": chosenEditStyle.circleSize ?? theme.editCircleWidth,
        "brushSize": chosenEditStyle.brushSize ?? theme.editBrushWidth,
        "blurSize": chosenEditStyle.blurSize ?? theme.editBlur,
        "textSize": chosenEditStyle.textSize ?? theme.editTextSize,
        "markerSize": chosenEditStyle.markerSize ?? theme.editMarkerSize,
        "highlightSize": chosenEditStyle.highlightSize ?? theme.editHighlightHeight
    })
    // The colour panel under the editor's toolbar is open
    property bool editColourOpen: false
    // The size panel under the editor's toolbar is open
    property bool editSizeOpen: false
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
            console.warn("qsshot: unknown translate site", theme.translateSite, "- using google");
        return "google";
    }
    readonly property string translateLanguage: {
        const l = String(theme.translateLanguage || "").trim();
        if (/^[A-Za-z]{2,3}([-_][A-Za-z0-9]{2,8})?$/.test(l))
            return l;

        if (l !== "")
            console.warn("qsshot: bad translate language", theme.translateLanguage, "- using en");
        return "en";
    }
    // Upload to a temporary public host ([upload] in config.toml; Litterbox
    // by default). Off unless QSS_ACTION has "upload" or [upload] enabled.
    property bool uploadActive: envActions.indexOf("upload") !== -1 || theme.uploadEnabled
    // Aspect ratio for region drags: "free" or "W:H". Default: QSS_RATIO
    // (--ratio) > [region] ratio. The Ratio button (or shift + R) picks one
    // for this screenshot only. Any W:H works from config; the picker
    // holds the common ones.
    readonly property var ratioPresets: ["free", "1:1", "4:3", "3:2", "16:9", "21:9", "3:4", "2:3", "9:16", "4:5"]
    readonly property int ratioColumns: 5
    readonly property string configuredRatio: normaliseRatio(root.qssEnv("RATIO") || theme.regionRatio)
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
    // How long the link lives: QSS_EXPIRY (--expiry) > [upload] expiry (24h).
    // The Keep button (shown while Upload is on) cycles it for this screenshot.
    readonly property var expiryChoices: ["1h", "12h", "24h", "72h"]
    readonly property string configuredExpiry: normaliseExpiry(root.qssEnv("EXPIRY") || theme.uploadExpiry)
    property string chosenExpiry: ""
    readonly property string uploadExpiry: chosenExpiry || configuredExpiry
    // File type: an ImageMagick coder name (PNG, JPEG, WEBP, ...) or ASK.
    // Default for every run: QSS_FORMAT (--format) > [save] format in
    // config.toml (JPEG if unset). Nothing is remembered between runs.
    readonly property string configuredFormat: normaliseFormat(root.qssEnv("FORMAT") || theme.saveFormat)
    readonly property bool askFormat: configuredFormat === "ASK"
    // Picked for this screenshot (button above the bar, or F). Each run is
    // one screenshot, so the next run starts from the default again.
    property string chosenFormat: ""
    readonly property string saveFormat: chosenFormat || (askFormat ? "JPEG" : configuredFormat)
    // What goes on the clipboard: "image" (default), "path" (the file's path
    // as text), "link" (the upload's link; only with Upload on), "text"
    // (OCR's text; only with OCR on) or "none" (save only). Default:
    // QSS_CLIPBOARD (--clipboard) > [save] clipboard.
    // The Clipboard button (or C) cycles it for this screenshot only.
    // Turning Upload on switches it to "link", OCR to "text" (OCR wins when
    // both are on from the start). "none" is not allowed with
    // Temp (nothing would be kept at all) or Lens (image search pastes the
    // image): turning either on switches it to "image".
    readonly property string configuredClipboard: normaliseClipboard(root.qssEnv("CLIPBOARD") || theme.saveClipboard)
    property string chosenClipboard: ""
    readonly property string clipboardMode: {
        // Picked at the QR prompt: qss_copy_qr copies, nothing else does
        if (qrCopy.length > 0)
            return "qr";
        // OCR defaults to Text, Upload to Link, also when on from the start
        let m = chosenClipboard || (ocrActive ? "text" : uploadActive ? "link" : configuredClipboard);
        if ((m === "link" && !uploadActive) || (m === "text" && !ocrActive))
            m = configuredClipboard;
        return m === "none" && (tempActive || lensActive) ? "image" : m;
    }
    // Strip metadata (EXIF, XMP, comments, dates) from what is saved, copied,
    // shared and pasted into image search. Default: QSS_METADATA (--metadata) > [save]
    // stripMetadata (true). The Metadata button (or M) flips it for this
    // screenshot only.
    readonly property bool configuredStrip: {
        const e = String(root.qssEnv("METADATA") || "").trim().toLowerCase();
        return e === "strip" ? true : e === "keep" ? false : theme.saveStripMetadata;
    }
    property string chosenStrip: ""
    readonly property bool stripMetadata: chosenStrip ? chosenStrip === "strip" : configuredStrip
    // Mouse cursor in the screenshot. Default: QSS_CURSOR (--cursor) >
    // cursor in config.toml (false). The Cursor button (or P) flips it for
    // this screenshot only.
    readonly property bool configuredCursor: {
        const e = String(root.qssEnv("CURSOR") || "").trim().toLowerCase();
        return e === "show" ? true : e === "hide" ? false : theme.cursor;
    }
    property string chosenCursor: ""
    // Detection in region mode (qss-detect on the stills): QSS_DETECT
    // (--detect on|off) > [region] detect (true). G flips it for this
    // screenshot only. Off while an aspect ratio is set, and without
    // stills (freeze = false)
    readonly property bool configuredDetect: {
        const e = String(root.qssEnv("DETECT") || "").trim().toLowerCase();
        return e === "on" ? true : e === "off" ? false : theme.regionDetect;
    }
    property string chosenDetect: ""
    readonly property bool detectWanted: chosenDetect ? chosenDetect === "on" : configuredDetect
    readonly property bool detectOn: detectWanted && regionRatio === "free"
    // What qss-detect found on every monitor, smallest first:
    // [{kind, x, y, w, h}] in layout coordinates
    property var detectAreas: []
    property bool detectStarted: false
    property var detectLines: []
    // Gradient in the region size label: QSS_SIZE_GRADIENT (--size-gradient
    // on|off) > [region] sizeGradient
    readonly property bool sizeGradient: {
        const e = String(root.qssEnv("SIZE_GRADIENT") || "").trim().toLowerCase();
        return e === "on" ? true : e === "off" ? false : theme.regionSizeGradient;
    }
    // Band speed: QSS_SIZE_GRADIENT_SPEED (--size-gradient-speed) >
    // [region] sizeGradientSpeed; 1 = one cycle every 2.4 s
    readonly property real sizeGradientSpeed: {
        const e = Number(root.qssEnv("SIZE_GRADIENT_SPEED") || "");
        return e > 0 ? e : theme.regionSizeGradientSpeed;
    }
    // Where the bar sits: QSS_BAR (--bar) > [gui] barPosition (bottom)
    readonly property string barPosition: {
        const e = String(root.qssEnv("BAR") || "").trim().toLowerCase();
        return ["top", "bottom", "left", "right"].indexOf(e) >= 0 ? e : theme.guiBarPosition;
    }
    readonly property bool barVertical: barPosition === "left" || barPosition === "right"
    // Side a hover tip opens on: towards the middle of the screen
    readonly property string tipSide: ({ "bottom": "above", "top": "below", "left": "right", "right": "left" })[barPosition]
    readonly property bool showCursor: chosenCursor ? chosenCursor === "show" : configuredCursor
    // Random file name (saved file, the file on the clipboard, a kept path)
    // instead of screenshot-<date>. Default: QSS_NAME (--name) > [save]
    // randomName (false). The Name button (or N) flips it for this
    // screenshot only.
    readonly property bool configuredRandomName: {
        const e = String(root.qssEnv("NAME") || "").trim().toLowerCase();
        return e === "random" ? true : e === "date" ? false : theme.saveRandomName;
    }
    property string chosenName: ""
    readonly property bool randomName: chosenName ? chosenName === "random" : configuredRandomName
    // AI upscale with upscayl-bin: "off", "auto" (short side under
    // [upscale] minEdge) or "always". Default: QSS_UPSCALE (--upscale) >
    // [upscale] mode. The Upscale button (or X) cycles it for this
    // screenshot only.
    readonly property var upscaleChoices: ["off", "auto", "always"]
    readonly property string configuredUpscale: {
        for (const v of [root.qssEnv("UPSCALE"), theme.upscaleMode]) {
            const e = String(v || "").trim().toLowerCase();
            if (upscaleChoices.indexOf(e) !== -1)
                return e;
        }
        return "off";
    }
    property string chosenUpscale: ""
    readonly property string upscaleMode: chosenUpscale || configuredUpscale
    // Rounded corners, cut out of the finished image: QSS_CORNERS (--corners)
    // > [corners] radius. "0" (off), pixels at the screen's size, "N%" of
    // the short side, or "auto" (Hyprland's own window rounding).
    // Given for this run it applies to every kind of capture, else to those
    // in [corners] appliesTo.
    readonly property string envCorners: normaliseCorners(root.qssEnv("CORNERS") || "")
    readonly property string configuredCorners: envCorners || normaliseCorners(theme.cornersRadius) || "0"
    // decoration:rounding, read by roundingProcess for "auto"; -1 = not yet
    property int hyprRounding: -1
    readonly property string cornerRadius: configuredCorners === "auto" ? String(Math.max(0, hyprRounding)) : configuredCorners
    readonly property bool cornersReady: configuredCorners !== "auto" || hyprRounding >= 0
    readonly property var cornerKinds: ["region", "window", "screen", "all-monitors", "all-separate", "all"]
    // Types whose files keep transparent corners; any other type gets
    // [corners] fill behind them. BMP and PSD are left out: many programs
    // ignore a BMP's alpha, and ImageMagick can't read its own PSD with one.
    readonly property var alphaFormats: ["PNG", "WEBP", "AVIF", "JXL", "HEIC", "GIF", "TIFF", "QOI", "JP2", "TGA", "ICO", "EXR", "DDS", "XPM"]

    function normaliseCorners(v) {
        const e = String(v).trim().toLowerCase();
        if (e === "off")
            return "0";
        if (e === "auto")
            return e;
        const m = e.match(/^(\d+(?:\.\d+)?)(%?)$/);
        if (m)
            return Number(m[1]) > 0 ? m[2] ? e : String(Math.max(1, Math.round(Number(m[1])))) : "0";
        if (e !== "")
            console.warn("qsshot: bad corner radius", v);
        return "";
    }

    // The radius for one kind of capture ("0" = square)
    function cornersFor(kind) {
        const on = envCorners || theme.cornersAppliesTo.indexOf("all") !== -1 || theme.cornersAppliesTo.indexOf(kind) !== -1;
        return on ? cornerRadius : "0";
    }

    // Rounding of the selection box: what the image will get (0 = square),
    // kept within [corners] selectionMin and selectionMax, or borderRadius
    // with matchSelection off
    function boxRadius(kind, w, h) {
        if (!theme.cornersMatchSelection)
            return theme.borderRadius;
        const c = cornersFor(kind), half = Math.max(0, Math.min(w, h) / 2);
        const r = c.endsWith("%") ? parseFloat(c) / 50 * half : Number(c);
        return Math.min(half, theme.cornersSelectionMax, Math.max(theme.cornersSelectionMin, r));
    }

    Process {
        id: roundingProcess

        running: theme.ready && root.configuredCorners === "auto" && root.hyprRounding < 0
        command: ["sh", "-c", "timeout 2 hyprctl getoption decoration:rounding -j"]
        stdout: StdioCollector {
            onStreamFinished: {
                const m = this.text.match(/"int"\s*:\s*(\d+)/);
                if (!m)
                    console.warn("qsshot: could not read Hyprland's rounding; corners stay square");
                root.hyprRounding = m ? Number(m[1]) : 0;
            }
        }
    }

    readonly property string clipboardLabel: copyPath ? "Path" : copyNone ? "None" : copyLink ? "Link" : copyText ? "Text" : "Image"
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
    // Default: QSS_ENGINES (--engines) > [search] engines (["google"]).
    readonly property var configuredEngines: normaliseEngines(root.qssEnv("ENGINES") || theme.searchEngines)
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
    readonly property bool picking: formatPicking || enginePicking || ratioPicking || qrScanning || qrPrompting
    // QR codes ([qr] enabled): a region or window shot is taken into qrDir
    // and scanned (scanQr) before the pipeline runs. With a code in it the
    // prompt asks what to copy; the pipeline then goes on with that same
    // image. Escape at the prompt drops the shot and goes back.
    property bool qrScanning: false
    property bool qrPrompting: false
    // startCapture's { images, dir }, waiting for the scan or the answer
    property var qrPending: null
    // Scratch dir with the scanned shot (0.png), "" = none
    property string qrDir: ""
    // [{ text, x, y, w, h }] in image pixels, from qss-qr
    property var qrCodes: []
    // Texts to copy instead of what the Clipboard pill says (one clipboard
    // entry each); empty = the pill's choice
    property var qrCopy: []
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
    // Stills for freeze, made by scripts/stills.sh before the overlay
    // appears (the launcher starts it at the key press, while Quickshell
    // loads; stillCmd waits for it): c-<output>.ppm is the screen at the key
    // press with the cursor as it really was, n-<output>.ppm is grabbed
    // later with the cursor hidden, patch.ppm a clean piece over the cursor
    // (patchRect). The overlay shows c-, with the patch on top for Hide;
    // without a patch (still content that changed past it, e.g. a hover
    // highlight that ended) Hide shows n-. The shot is cut from the same
    // files: what you see is what is captured.
    // Until they exist the overlays stay unmapped. stillDir "" after
    // stillsDone = the grab failed: the overlays fall back to a
    // ScreencopyView.
    property string stillDir: ""
    // [x, y, width, height] of patch.ppm in layout coordinates, or null
    // (no box, or moving content: Hide then uses the n- stills)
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
            console.warn("qsshot: unknown clipboard setting", c, "- using image");
        return "image";
    }

    // Engine ids from a list or a "a, b c" string: known ones only, in the
    // order of searchEngineList, at least one (Google Lens).
    function normaliseEngines(v) {
        const want = (Array.isArray(v) ? v.map(String) : String(v || "").split(/[\s,+]+/)).map((e) => e.trim().toLowerCase()).filter((e) => e.length > 0);
        const ids = searchEngineList.map((e) => e.id);
        for (const e of want) {
            if (e !== "all" && ids.indexOf(e) === -1)
                console.warn("qsshot: unknown search engine", e);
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
    // the screenshots folder: 36^5 = 60 million names at the shortest.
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
            console.warn("qsshot: unknown upload expiry", e, "- using 24h");
        return "24h";
    }

    // "16:9", "16x9", "16/9" -> "16:9"; "free", "" or anything else -> "free"
    function normaliseRatio(r) {
        const s = String(r || "").trim().toLowerCase();
        const m = s.match(/^(\d+(?:\.\d+)?)\s*[:x\/]\s*(\d+(?:\.\d+)?)$/);
        if (m && Number(m[1]) > 0 && Number(m[2]) > 0)
            return Number(m[1]) + ":" + Number(m[2]);

        if (s !== "" && s !== "free")
            console.warn("qsshot: unknown ratio", r, "- using free");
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

    function toggleDetect() {
        chosenDetect = detectWanted ? "off" : "on";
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
            console.warn("qsshot: unknown save format", f, "- using JPEG");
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
    // being the target path in screenshotsDir() without an extension.
    // With format = "ask" the picker opens first (Temp too: the clipboard
    // gets the chosen format).
    // scanned: scanQr has been here already.
    function startCapture(images, dir, scanned) {
        if (askFormat && !chosenFormat) {
            openPicker(images, dir);
            return ;
        }
        if (!scanned && theme.qrEnabled && (images[0].kind === "region" || images[0].kind === "window")) {
            qrPending = { "images": images, "dir": dir };
            scanQr(!theme.freeze || stillDir === "");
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

    // Take the waiting shot into its own scratch dir and look for QR codes.
    // First quietly from the stills, with the overlay still up. If that
    // can't be done (freeze off, scaled monitor; exit 3), live: grim sees
    // the screen, so the overlay's own parts must be gone first.
    function scanQr(live) {
        qrScanning = true;
        capturing = live;
        const grim = qrPending.images[0].grim;
        // (named like the stills, so stillCmd sweeps one left by a crash)
        qrProcess.live = live;
        qrProcess.command = ["sh", "-c", root.cursorFns + root.pipelineFns + `
qss_dir=$(mktemp -d "\${XDG_RUNTIME_DIR:-/tmp}/qsshot-still.qr.XXXXXX") || exit 1
qss_kept=
trap 'qss_cursor_show; [ -n "$qss_kept" ] || rm -rf "$qss_dir"' EXIT; trap 'exit 130' HUP INT TERM
${stillVars()}
` + (live ? `sleep 0.1; qss_capture 0 ${grim} || exit 1; qss_cursor_show` : `qss_still_cap "$qss_dir/0.png" ${grim} || exit 3`) + `
qss_qb=${shellEscape(root.qrLocalBin)}
[ -x "$qss_qb" ] || qss_qb=$(command -v qss-qr) || echo "qss-qr not found: QR codes are not detected (cargo build --release)" >&2
qss_q=; [ -z "$qss_qb" ] || qss_q=$(timeout 10 "$qss_qb" "$qss_dir/0.png")
qss_kept=1
printf '%s\n%s\n' "$qss_dir" "\${qss_q:-[]}"
`];
        qrProcess.running = true;
    }

    // out: "DIR\nJSON"; "" = the scan failed, so just take the shot as usual
    function qrScanned(out) {
        const nl = out.indexOf("\n");
        qrDir = nl > 0 ? out.slice(0, nl) : "";
        let codes = [];
        try {
            codes = qrDir ? JSON.parse(out.slice(nl + 1)) : [];
        } catch (e) {
            console.warn("qsshot: bad qss-qr output:", e);
        }
        qrScanning = false;
        if (codes.length === 0) {
            finishQr();
            return ;
        }
        qrCodes = codes;
        capturing = false;
        qrPrompting = true;
    }

    function finishQr() {
        const p = qrPending;
        qrPending = null;
        qrPrompting = false;
        qrCodes = [];
        startCapture(p.images, p.dir, true);
    }

    // The prompt's answer: 1 = as the Clipboard pill says, 2 = the code's
    // text (every code's, one per line), 3 = every code's as its own entry
    function chooseQr(n) {
        if (!qrPrompting || (n === 3 && qrCodes.length < 2))
            return ;

        const texts = qrCodes.map((c) => c.text);
        qrCopy = n === 1 ? [] : n === 2 ? [texts.join("\n")] : texts;
        finishQr();
    }

    // Back to picking (or to the editor, shapes and all), options untouched
    function cancelQr() {
        Quickshell.execDetached(["rm", "-rf", "--", qrDir]);
        qrDir = "";
        qrPending = null;
        qrPrompting = false;
        qrCodes = [];
        if (editConfirmed) {
            editConfirmed = false;
            editing = true;
        } else {
            const r = allScreensRect();
            regionSelection.clear(r.x, r.y);
        }
    }

    // Shell variables that tell qss_capture where the shot comes from.
    // With freeze it is cut from the stills the overlay shows (the patch
    // only when the cursor is hidden). If grim has to capture the screen
    // instead, the live cursor (the + of the overlay) is hidden with
    // freeze, and without it whenever the cursor is hidden.
    function stillVars() {
        const useStills = theme.freeze && root.stillDir !== "";
        const withPatch = useStills && !root.showCursor && root.patchRect;
        return `qss_still=${useStills ? shellEscape(root.stillDir) : ""}; qss_still_pre=${root.showCursor || root.patchRect ? "c" : "n"}; qss_mons=${shellEscape(root.monitorTable())}; qss_patch=${withPatch ? shellEscape(root.patchRect.join(" ")) : ""}; qss_cap_hide=${theme.freeze || !root.showCursor ? 1 : ""}`;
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
        const home = Quickshell.env("HOME");
        const set = String(root.qssEnv("SAVE_DIR") || theme.saveDir).trim().replace(/^~(?=\/|$)/, home).replace(/(?!^)\/+$/, "");
        if (set)
            return set.startsWith("/") ? set : `${home}/${set}`;

        const picturesBase = Quickshell.env("XDG_PICTURES_DIR") || (home + "/Pictures");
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
    //   dest:    target file in screenshotsDir() (ignored with temp),
    //            with the extension of root.saveFormat (set by startCapture)
    //   focused: the image that goes to the clipboard, Lens and OCR
    // Steps, per produced image:
    //   1 capture  into the scratch dir as "$qss_dir/<i>.png" (every image first: one frozen moment)
    //     upscale  upscayl-bin, in place, if [upscale] mode asks (auto: small images only)
    //   2 edit     satty, one image at a time; keeps what the user saved or copied, Escape drops the image
    //   3 copy     focused image to the clipboard, in root.saveFormat
    //   4 save     to screenshotsDir() in root.saveFormat, unless temp
    //              (both convert with ImageMagick once, via qss_conv)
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
        const s = [root.ocrFn + root.translateFn + root.lensFn + root.uploadFn + root.cursorFns + root.pipelineFns + root.scratchDirCmd(root.qrDir), `qss_focus=${focus}; qss_pics=${shellEscape(dir)}; qss_lens_hold=${root.lensActive && (root.copyText || root.copyPath || root.copyLink || root.qrCopy.length > 0) ? 1 : ""}; qss_ocr_copy=${root.copyText ? 1 : ""}; qss_expiry=${shellEscape(root.uploadExpiry)}`,
            `qss_fmt=${shellEscape(root.saveFormat)}; qss_ext=${shellEscape(formatExt(root.saveFormat))}; qss_quality=${Math.max(0, Math.min(100, Math.round(theme.saveQuality || 0)))}; qss_strip=${root.stripMetadata ? 1 : ""}; qss_opt=${theme.saveOptimise ? 1 : ""}; qss_mime=${shellEscape(formatMime(root.saveFormat))}; qss_copy_bin=${shellEscape(root.copyLocalBin)}; qss_edit_bin=${shellEscape(root.editLocalBin)}`];
        s.push(stillVars());
        // scanQr has taken the shot already: it is 0.png in the scratch dir
        if (root.qrDir)
            s.push("qss_has 0 && qss_ncap=1");
        else
            for (let i = 0; i < images.length; i++)
                s.push(`qss_capture ${i} ${images[i].grim}`);
        s.push("qss_cursor_show");
        // Tells the overlay it may hide now (screenshotProcess stdout)
        s.push("echo qss:captured");
        s.push(`[ "$qss_ncap" -gt 0 ] || exit 1`);
        // Upscale first, so editing, the clipboard, saving, image search and
        // OCR all get the bigger image (and annotations aren't upscaled)
        if (root.upscaleMode !== "off") {
            const sc = [2, 3, 4].indexOf(theme.upscaleScale) !== -1 ? theme.upscaleScale : 2;
            s.push(`qss_up_mode=${shellEscape(root.upscaleMode)}; qss_up_min=${Math.max(1, Math.round(theme.upscaleMinEdge))}; qss_up_scale=${sc}; qss_up_model=${shellEscape(theme.upscaleModel)}; qss_up_models=${shellEscape(theme.upscaleModels)}; qss_up_bin=${shellEscape(theme.upscaleBin)}`);
            for (let i = 0; i < images.length; i++)
                s.push(`qss_upscale ${i}`);
        }
        // The radius in the image's own pixels, before satty can crop it
        for (let i = 0; i < images.length; i++) {
            if (images[i].corners !== "0")
                s.push(`qss_corner_size ${i} ${shellEscape(images[i].corners)} ${images[i].width}`);
        }
        // Built-in editor: the shapes drawn on the overlay (one image).
        // Anything it can't take (All separate) still opens satty.
        if (root.editConfirmed && root.editArea) {
            if (root.editOps.length > 0)
                s.push(`qss_annotate 0 ${shellEscape(writeEditJson())}`);
        } else if (root.editActive && !gradia) {
            for (let i = 0; i < images.length; i++)
                s.push(`qss_edit ${i}`);
        }
        // Last change to the pixels: everything after only converts or sends
        if (images.some((im) => im.corners !== "0")) {
            s.push(`qss_corner_fill=${shellEscape(root.alphaFormats.indexOf(root.saveFormat) !== -1 ? "" : theme.cornersFill)}`);
            for (let i = 0; i < images.length; i++)
                s.push(`qss_corners ${i}`);
        }
        // gradia alone keeps its old behaviour: a single capture is not copied
        if (root.clipboardMode === "image" && (!gradia || multi))
            s.push(`qss_copy ${focus} ${shellEscape(images[focus].dest)}`);
        // Last code first, so the first one is what pastes
        const copyQr = "qss_copy_qr " + root.qrCopy.map((t) => shellEscape(t)).reverse().join(" ");
        if (root.qrCopy.length > 0)
            s.push(copyQr);
        // Lossless shrink, before anything keeps a file (save, path, share);
        // with Temp and only the image copied nothing is kept, so skip it
        if (theme.saveOptimise && (!root.tempActive || root.copyPath || root.shareActive || root.uploadActive)) {
            for (let i = 0; i < images.length; i++)
                s.push(`qss_shrink_img ${i}`);
        }
        if (!root.tempActive) {
            for (let i = 0; i < images.length; i++)
                s.push(`qss_save ${i} ${shellEscape(images[i].dest)}`);
        }
        // Path mode: after saving, so the path is the saved file (or a copy
        // kept in the temp folder with Temp). Every image's path, one per line.
        if (root.copyPath)
            s.push("qss_copy_path " + images.map((im, i) => `${i} ${shellEscape(im.dest)}`).join(" "));
        if (root.shareActive) {
            for (let i = 0; i < images.length; i++)
                s.push(`qss_share ${i}`);
            // A local path is no use on the phone, and with None the
            // clipboard holds something unrelated
            if (root.clipboardMode === "image")
                s.push("qss_share_clipboard");
        }
        // Upload every image; Link mode puts the links on the clipboard (or
        // the image, if no upload worked). Before Lens, which can then
        // search by the focused image's link.
        if (root.uploadActive) {
            for (let i = 0; i < images.length; i++)
                s.push(`qss_upload ${i} ${shellEscape(images[i].dest)}`);
            if (root.copyLink)
                s.push(`qss_copy_link ${focus} ${shellEscape(images[focus].dest)}`);
        }
        // Per engine: page to paste in, link-search template ("" = none), name
        if (root.lensActive)
            s.push(`qss_lens_image ${focus} ` + root.searchEngines.map((id) => {
                const e = root.engineById(id);
                return [e.url, root.uploadActive ? (e.byUrl || "") : "", e.name].map((x) => shellEscape(x)).join(" ");
            }).join(" "));
        if (root.ocrActive)
            s.push(`if qss_has ${focus}; then qss_op="$qss_dir/${focus}.square.png"; [ -s "$qss_op" ] || qss_op=$(qss_path ${focus}); qss_ocr "$qss_op"; fi`);
        // Text mode, but no text: copy the image instead, so the clipboard
        // isn't left empty (or with only Lens's one-paste offers)
        if (root.copyText)
            s.push(`if [ -z "$qss_ocr_copied" ]; then qss_lens_stop; qss_copy ${focus} ${shellEscape(images[focus].dest)}; fi`);
        // After OCR: its text is on the clipboard (DeepL and long text paste it)
        if (root.ocrActive && root.translateActive)
            s.push(`if [ -n "$qss_ocr_ok" ]; then qss_translate "$qss_o"; fi`);
        if (gradia) {
            // gradia edits the saved file itself; no notification (old behaviour)
            // The saved file is dest, or base.png if the type couldn't be written
            for (let i = 0; i < images.length; i++) {
                const paths = [images[i].dest, images[i].base + ".png"].map((f) => shellEscape(f));
                const open = paths.map((e) => multi ? `gradia ${e} || flatpak run be.alexandervanhee.gradia ${e}` : `hyprctl dispatch exec -- "gradia ${e} || flatpak run be.alexandervanhee.gradia ${e}"`);
                s.push(`if [ -f ${paths[0]} ]; then ${open[0]}; elif [ -f ${paths[1]} ]; then ${open[1]}; fi`);
            }
        } else {
            s.push("qss_notify");
        }
        // Path or Link mode: Lens borrowed the clipboard for one paste per
        // engine (qss_lens_hold): wait for them, then put the path or link
        // back. In Text mode OCR does this wait itself and copies its text.
        if (root.lensActive && (root.copyPath || root.copyLink))
            s.push("qss_lens_restore");
        if (root.lensActive && root.qrCopy.length > 0)
            s.push(`if [ -n "$qss_lens_pid" ]; then qss_lens_wait; ${copyQr}; fi`);
        s.push("qss_linger");
        s.push("exit 0");
        return s.join("\n");
    }

    // kind: what is captured, a name from cornerKinds (for [corners])
    function saveScreenshot(x, y, width, height, screenName, kind) {
        if (root.capturing || root.picking)
            return ;

        // Built-in editor: keep the area up to draw on first
        if (root.inlineEdit && !root.editConfirmed) {
            startEditing(x, y, width, height, screenName, kind);
            return ;
        }
        const dir = screenshotsDir();
        const timestamp = Qt.formatDateTime(new Date(), "yyyy-MM-dd_hh-mm-ss");
        root.lastTimestamp = timestamp;
        startCapture([{
            "grim": "-g " + shellEscape(grimGeometry(x, y, width, height, screenName)),
            "base": `${dir}/screenshot-${timestamp}`,
            "focused": true,
            "width": Math.round(width),
            "corners": cornersFor(kind),
            "kind": kind
        }], dir);
    }

    function startEditing(x, y, width, height, screenName, kind) {
        const g = toGlobal(x, y, screenName);
        root.editArea = { x: g.x, y: g.y, w: width, h: height, lx: x, ly: y, screen: screenName, kind: kind };
        root.editOps = [];
        root.editPast = [];
        root.editFuture = [];
        root.editSelected = -1;
        root.editGroup = [];
        root.editCurrent = null;
        root.editDrag = null;
        root.editShift = Qt.point(0, 0);
        root.editMoveStart = null;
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
        root.editSizeOpen = false;
        root.editOps = [];
        root.editPast = [];
        root.editFuture = [];
        root.editSelected = -1;
        root.editGroup = [];
        root.editCurrent = null;
        root.editDrag = null;
        root.editShift = Qt.point(0, 0);
        root.editMoveStart = null;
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
            root.editSizeOpen = false;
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
        root.editSizeOpen = false;
        root.editConfirmed = true;
        saveScreenshot(a.lx, a.ly, a.w, a.h, a.screen, a.kind);
    }

    // Call before a change that undo should take back
    // Alt + drag inside the area moves it (EditLayer areaMoved). The shapes
    // stay on the screen content they mark: their coordinates, and the
    // undo history's, shift back by the move. The area stays inside the
    // box round all monitors. Not an undo step itself.
    property var editMoveStart: null
    property point editShift: Qt.point(0, 0)
    // A Select move in progress (EditLayer dragShift), shared by every monitor
    property var editDrag: null

    function shiftedOp(op, dx, dy) {
        const o = Object.assign({}, op);
        if (o.t === "arrow" || o.t === "line") {
            o.x1 += dx;
            o.y1 += dy;
            o.x2 += dx;
            o.y2 += dy;
        } else if (o.t === "brush" || o.t === "erase") {
            o.p = o.p.map((v, k) => v + (k % 2 ? dy : dx));
        } else {
            o.x += dx;
            o.y += dy;
        }
        return o;
    }

    function editMoveArea(phase, gx, gy) {
        const a = root.editArea;
        if (!a)
            return ;
        if (phase === "begin") {
            root.commitTyping();
            root.editColourOpen = false;
            root.editSizeOpen = false;
            root.editMoveStart = { "px": gx, "py": gy, "area": a, "ops": root.editOps };
            return ;
        }
        const st = root.editMoveStart;
        if (!st)
            return ;
        let nx = st.area.x, ny = st.area.y;
        if (phase !== "cancel") {
            const sc = Quickshell.screens;
            const l = Math.min(...sc.map((m) => m.x)), t = Math.min(...sc.map((m) => m.y));
            const r = Math.max(...sc.map((m) => m.x + m.width)), b = Math.max(...sc.map((m) => m.y + m.height));
            nx = Math.round(Math.max(l, Math.min(r - a.w, st.area.x + gx - st.px)));
            ny = Math.round(Math.max(t, Math.min(b - a.h, st.area.y + gy - st.py)));
        }
        const dx = nx - st.area.x, dy = ny - st.area.y;
        const shift = (ops) => ops.map((op) => shiftedOp(op, -dx, -dy));
        // Moved back to where it was: the area as it came (window, screen)
        root.editArea = dx === 0 && dy === 0 ? st.area : Object.assign({}, a, { "x": nx, "y": ny, "lx": nx, "ly": ny, "screen": "*" });
        regionSelection.show(nx, ny, a.w, a.h);
        // While dragging the shapes are only drawn shifted (shifting every
        // shape on each move redrew them all); they move for real at the end
        if (phase === "move") {
            root.editShift = Qt.point(-dx, -dy);
            return ;
        }
        root.editOps = shift(st.ops);
        root.editShift = Qt.point(0, 0);
        root.editMoveStart = null;
        if (dx !== 0 || dy !== 0) {
            root.editPast = root.editPast.map(shift);
            root.editFuture = root.editFuture.map(shift);
        }
    }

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

    // A style pill or the colour panel changed `key` (colour, arrowRound, lineRound, brushRound,
    // arrowOpen, boxRound, boxStyle, arrowSize, lineSize, boxSize,
    // circleSize, brushSize, blurSize, textSize,
    // markerSize, highlightSize): new shapes get it, and so does the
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
            if (key === "textSize")
                t.size = value;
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
        else if (op.t === "brush" && key === "brushRound")
            op.r = value;
        // Line width: each tool has its own (a straightened brush stroke is a line)
        else if (op.s !== undefined && ({ "arrow": "arrowSize", "line": "lineSize", "rect": "boxSize", "ellipse": "circleSize", "brush": "brushSize" })[op.t] === key)
            op.s = value;
        else if (op.t === "rect" && op.f === "blur" && key === "blurSize")
            op.b = value;
        else if (op.t === "text" && key === "textSize" && op.size > 0) {
            // Text metrics grow with the font: scale the measured box
            const k = value / op.size;
            for (const f of ["w", "h", "bl", "lh", "px", "py"])
                op[f] = op[f] * k;
            op.size = value;
        } else if (op.t === "marker" && key === "markerSize" && op.d > 0) {
            // Same centre, digits in step with the circle
            op.size = op.size * value / op.d;
            op.d = value;
        }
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

    // A box's style fields for qss-edit: f and b, left out for an outline
    function editBoxFields(style) {
        if (style === "fill" || style === "blur")
            return { f: style, b: theme.editBlur };
        return { f: undefined, b: undefined };
    }

    // The shapes go to qss-edit in a file: brush strokes can make the JSON
    // too big for one command-line argument (128 KiB on Linux), and the
    // whole pipeline is one. qss_annotate deletes the file.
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

    // What qss-edit reads: the area's size and its shapes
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
            root.editTyping = { "index": index, "x": op.x, "y": op.y, "text": op.text, "c": op.c, "bc": op.bc || "", "size": op.size };
        } else {
            const st = root.editStyle;
            root.editTyping = { "index": -1, "x": x, "y": y, "text": "", "c": st.colour, "bc": st.textFill ? textBackground(st.colour) : "", "size": st.textSize };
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
        // once the pipeline prints "qss:captured" (grim must see the overlay,
        // and hiding the cursor first can take up to ~1.5 s).
        root.hideAfterCapture = (root.editActive && !root.editConfirmed) || root.shareActive || root.uploadActive || root.lensActive || root.ocrActive || theme.saveOptimise || root.upscaleMode !== "off" || root.qrCopy.length > 1;
    }

    property bool hideAfterCapture: false

    // Runs the QSS_MODE instant capture once every monitor has its frozen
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
            saveScreenshot(0, 0, focused.modelData.width, focused.modelData.height, focused.modelData.name, "screen");
        else if (root.instantCapture === "allCombined")
            captureAllCombined();
        else
            captureAllSeparate();
    }

    function captureAllCombined() {
        const r = allScreensRect();
        saveScreenshot(r.x, r.y, r.width, r.height, "*", "all-monitors");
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
                "focused": false,
                "width": s.width,
                "corners": cornersFor("all-separate")
            });
        }
        if (images.length === 0)
            return ;

        images[focusedIndex].focused = true;
        root.lastTimestamp = timestamp;
        startCapture(images, dir);
    }

    // Private 0700 dir on tmpfs ($XDG_RUNTIME_DIR), removed when the script ends.
    // dir: take over this one (from scanQr) instead of making one.
    function scratchDirCmd(dir) {
        return (dir ? `qss_dir=${shellEscape(dir)}; ` : "qss_dir=$(mktemp -d \"${XDG_RUNTIME_DIR:-/tmp}/qsshot.XXXXXX\") || exit 1; ")
            + "trap 'qss_cursor_show; rm -rf \"$qss_dir\"' EXIT; trap 'exit 130' HUP INT TERM; ";
    }

    // qss_lens FILE URL...: put the image on the clipboard, open every image
    // search engine in the browser and ask the user to paste it (Ctrl+V).
    // Why not upload it ourselves: Lens ties the results to the session
    // cookie (NID) of whoever uploaded, so a results link from curl shows
    // "Expired visual search" in the user's browser. A local page that POSTs
    // the image doesn't work either: Google's consent cookie is SameSite=Lax,
    // so it isn't sent on that POST and EU/UK users land on the consent wall.
    // Pasting into the page uses the browser's own session, so it always works,
    // and the same goes for every other engine.
    // With OCR or Path on (qss_lens_hold=1) the image is offered for one paste
    // per engine, and qss_lens_wait lets the text or path take over after that.
    readonly property string lensFn: `qss_lens_pid=
# qss_lens FILE NPASTE URLS: put the image on the clipboard for the NPASTE
# engines that need a paste (0: leave the clipboard alone, every engine
# searches by link), then open every URL (one per line in URLS).
qss_lens() {
    qss_lf=$1; qss_ln=$2
    if [ "$qss_ln" -gt 0 ] && [ -n "$qss_lens_hold" ]; then
        # One paste per engine, then qss_lens_wait lets OCR text, the path
        # or the link take the clipboard. Each wl-copy serves a single paste.
        # The trap stops the running wl-copy too when qss_lens_wait gives up.
        (
            qss_c=
            trap 'kill "$qss_c" 2>/dev/null; exit 0' TERM
            qss_k=0
            while [ $qss_k -lt $qss_ln ]; do
                wl-copy --foreground --paste-once --type image/png < "$qss_lf" &
                qss_c=$!
                wait "$qss_c" || break
                qss_k=$((qss_k + 1))
            done
        ) &
        qss_lens_pid=$!
    elif [ "$qss_ln" -gt 0 ]; then
        # Nothing else wants the clipboard: the image stays until you copy
        # something else. qss_copy has already put it there (with the PNG
        # browsers paste), so only copy if it couldn't.
        [ -n "$qss_copied" ] || wl-copy --type image/png < "$qss_lf" || return 1
    fi
    qss_lok=
    # One URL per line; no globbing ("?" in a URL is a glob character)
    set -f; qss_oifs=$IFS; IFS='
'
    for qss_u in $3; do setsid -f xdg-open "$qss_u" >/dev/null 2>&1 && qss_lok=1; done
    IFS=$qss_oifs; set +f
    [ -n "$qss_lok" ] || return 1
    if [ "$qss_ln" -gt 0 ]; then
        notify-send -a qsshot -t 10000 'Image search' "Press Ctrl+V in each page to search your screenshot: $qss_lens_paste_names"
    fi
}
# Wait until every engine has had its paste (max 5 minutes)
qss_lens_wait() {
    [ -n "$qss_lens_pid" ] || return 0
    qss_n=0
    while kill -0 "$qss_lens_pid" 2>/dev/null && [ $qss_n -lt 600 ]; do sleep 0.5; qss_n=$((qss_n + 1)); done
    qss_lens_stop
}
# Stop serving one-paste offers now
qss_lens_stop() { [ -z "$qss_lens_pid" ] || kill "$qss_lens_pid" 2>/dev/null; qss_lens_pid=; }
`

    // qss_ocr FILE: OCR with a vision model (qss-ocr from scripts/ocr.rs, config from theme [ocr]),
    // put the text on the clipboard (replaces the image), notify with a preview.
    // A build in the repo (cargo build --release) wins over qss-ocr on PATH,
    // so running from a checkout uses the code next to this file.
    // qss_upload I DEST: upload image I with qss-upload (scripts/upload.rs,
    // config from theme [upload]) and collect its link in qss_links (one per
    // line); the focused image's link is qss_link. The file sent is the saved
    // one, else a copy named like DEST (in the chosen type, stripped if
    // asked), so the host sees a proper name. A build in the repo wins over
    // qss-upload on PATH.
    readonly property string uploadLocalBin: decodeURIComponent(Qt.resolvedUrl("target/release/qss-upload").toString().replace(/^file:\/\//, ""))
    readonly property string uploadFn: `qss_links=; qss_link=; qss_nlinks=0; qss_upload_err=
qss_upload_bin=${shellEscape(root.uploadLocalBin)}
qss_upload() {
    qss_has "$1" || return 0
    [ -x "$qss_upload_bin" ] || qss_upload_bin=$(command -v qss-upload) || qss_upload_bin=
    if [ -z "$qss_upload_bin" ]; then qss_upload_err="qss-upload not found (cargo build --release)"; return 0; fi
    if [ -s "$qss_dir/$1.out" ]; then qss_uf=$(cat "$qss_dir/$1.out")
    else
        qss_un=$(basename -- "$2")
        if qss_conv "$1"; then qss_us=$(qss_conv_path "$1")
        else qss_us="$qss_dir/$1.png"; qss_un="\${qss_un%.*}.png"; fi
        mkdir -p "$qss_dir/up$1" && cp -f "$qss_us" "$qss_dir/up$1/$qss_un" || { qss_upload_err="could not prepare the file"; return 0; }
        qss_uf="$qss_dir/up$1/$qss_un"
    fi
    if qss_u=$(QSS_UPLOAD_EXPIRY="$qss_expiry" QSS_UPLOAD_URL=${shellEscape(theme.uploadUrl)} QSS_UPLOAD_FILE_FIELD=${shellEscape(theme.uploadFileField)} QSS_UPLOAD_FIELDS=${shellEscape(theme.uploadFields.join("\n"))} QSS_UPLOAD_HEADERS=${shellEscape(theme.uploadHeaders.join("\n"))} QSS_UPLOAD_RESPONSE=${shellEscape(theme.uploadResponse)} QSS_UPLOAD_TIMEOUT=${shellEscape(theme.uploadTimeout)} "$qss_upload_bin" "$qss_uf" 2>"$qss_dir/upload.err"); then
        qss_links="\${qss_links:+$qss_links
}$qss_u"; qss_nlinks=$((qss_nlinks + 1))
        [ "$1" != "$qss_focus" ] || qss_link=$qss_u
    else qss_upload_err=$(tail -n 1 "$qss_dir/upload.err" | cut -c1-200); [ -n "$qss_upload_err" ] || qss_upload_err="qss-upload failed"; fi
}
# Link mode: the links on the clipboard. If no upload worked, the image
# instead, so you still have something to paste (and Lens keeps it).
qss_copy_link() {
    if [ -n "$qss_links" ]; then printf '%s' "$qss_links" | wl-copy --type text/plain && qss_copied=link
    else qss_lens_hold=; qss_copy "$1" "$2"; fi
}
# Percent-encode a link for a search URL's query
qss_urlenc() { printf '%s' "$1" | sed 's/%/%25/g; s/:/%3A/g; s#/#%2F#g; s/?/%3F/g; s/&/%26/g; s/=/%3D/g; s/#/%23/g; s/+/%2B/g; s/ /%20/g'; }
`

    // qss_translate TEXT: open TEXT in the [translate] site (setsid -f
    // xdg-open, like image search). Google and Bing take the text in the
    // address and translate straight away; DeepL ignores text there unless
    // the source language is given, so it opens empty and you paste (OCR
    // has put the text on the clipboard). Text too long for the address
    // (Bing refuses URLs over ~4 KB, Google over ~16 KB) is pasted too.
    readonly property string translateFn: `qss_translated=; qss_tr_paste=; qss_tr_err=; qss_tr_name=
# qss_urlenc_all TEXT: percent-encode every byte but letters, digits and -._~
qss_urlenc_all() {
    printf '%s' "$1" | od -An -tx1 -v | LC_ALL=C awk 'BEGIN { for (i = 0; i < 256; i++) h[sprintf("%02x", i)] = i }
        { for (j = 1; j <= NF; j++) { c = h[$j]; if ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 46 || c == 95 || c == 126) printf "%c", c; else printf "%%%s", toupper($j) } }'
}
qss_translate() {
    qss_tl=$(qss_urlenc_all ${shellEscape(root.translateLanguage)})
    qss_tr_name=${shellEscape(root.translateSites[root.translateSite])}
    case ${shellEscape(root.translateSite)} in
        deepl) qss_tr_url="https://www.deepl.com/translator"; qss_tr_max=0 ;;
        bing) qss_tr_url="https://www.bing.com/translator?from=auto-detect&to=$qss_tl"; qss_tr_max=3800 ;;
        *) qss_tr_url="https://translate.google.com/?sl=auto&tl=$qss_tl&op=translate"; qss_tr_max=6000 ;;
    esac
    qss_tr_paste=1
    if [ "$qss_tr_max" -gt 0 ]; then
        qss_te=$(qss_urlenc_all "$1")
        if [ \${#qss_te} -le "$qss_tr_max" ]; then qss_tr_url="$qss_tr_url&text=$qss_te"; qss_tr_paste=; fi
    fi
    # The page opens empty: it needs the text on the clipboard, whatever
    # the Clipboard pill says
    if [ -n "$qss_tr_paste" ] && [ -z "$qss_ocr_copied" ]; then qss_ocr_copy_text; fi
    if setsid -f xdg-open "$qss_tr_url" >/dev/null 2>&1; then qss_translated=1; else qss_tr_err=1; fi
}
`

    // qss-copy (scripts/clip.rs): a build in the repo wins over PATH, as for qss-ocr
    readonly property string copyLocalBin: decodeURIComponent(Qt.resolvedUrl("target/release/qss-copy").toString().replace(/^file:\/\//, ""))
    readonly property string detectLocalBin: decodeURIComponent(Qt.resolvedUrl("target/release/qss-detect").toString().replace(/^file:\/\//, ""))
    readonly property string qrLocalBin: decodeURIComponent(Qt.resolvedUrl("target/release/qss-qr").toString().replace(/^file:\/\//, ""))
    readonly property string editLocalBin: decodeURIComponent(Qt.resolvedUrl("target/release/qss-edit").toString().replace(/^file:\/\//, ""))
    readonly property string ocrLocalBin: decodeURIComponent(Qt.resolvedUrl("target/release/qss-ocr").toString().replace(/^file:\/\//, ""))
    readonly property string ocrFn: "qss_ocr() { "
        + "notify-send -a qsshot -t 4000 'Extracting text…' " + shellEscape("OCR with " + (theme.ocrModel || "deepseek-ocr:3b")) + "; "
        + "qss_ocr_bin=" + shellEscape(root.ocrLocalBin) + "; "
        + "[ -x \"$qss_ocr_bin\" ] || qss_ocr_bin=$(command -v qss-ocr) || qss_ocr_bin=; "
        + "if [ -z \"$qss_ocr_bin\" ]; then qss_o='qss-ocr not found. Run: cargo build --release (in the qsshot folder)'; qss_rc=127; "
        + "else qss_o=$(QSS_OCR_PROVIDER=" + shellEscape(theme.ocrProvider) + " QSS_OCR_ENDPOINT=" + shellEscape(theme.ocrEndpoint)
        + " QSS_OCR_MODEL=" + shellEscape(theme.ocrModel) + " QSS_OCR_PROMPT=" + shellEscape(theme.ocrPrompt)
        + " QSS_OCR_API_KEY_ENV=" + shellEscape(theme.ocrApiKeyEnv) + " QSS_OCR_TIMEOUT=" + shellEscape(theme.ocrTimeout)
        + " QSS_OCR_TIDY=" + (theme.ocrTidy ? "true" : "false")
        + " \"$qss_ocr_bin\" \"$1\" 2>&1); qss_rc=$?; fi; "
        + "if [ $qss_rc -ne 0 ]; then notify-send -u critical -a qsshot 'OCR failed' \"$qss_o\"; "
        + "elif [ -z \"$qss_o\" ]; then notify-send -a qsshot 'No text found' \"$([ -z \"$qss_ocr_copy\" ] || echo 'The image is copied instead')\"; "
        + "else qss_ocr_ok=1; qss_ocr_title='Text found'; "
        + "if [ -n \"$qss_ocr_copy\" ]; then qss_ocr_copy_text && qss_ocr_title='Text copied'; fi; "
        + "notify-send -a qsshot \"$qss_ocr_title\" \"$(printf '%s' \"$qss_o\" | head -c 240)\"; fi; }; "
        // After Lens's pastes, put the text on the clipboard
        + "qss_ocr_copy_text() { qss_lens_wait; printf '%s' \"$qss_o\" | wl-copy --type text/plain && qss_ocr_copied=1; }; "

    // qss_cursor_hide / qss_cursor_show, shared by the pipeline and the
    // still grab at start (stillCmd). Need $qss_dir for their scratch files.
    // Cursor hiding (scripts/cursor.sh, shared with scripts/stills.sh):
    // qss_cursor_hide [settle], qss_cursor_show
    readonly property string cursorFns: ". " + shellEscape(scriptPath("cursor.sh")) + "\n"

    function scriptPath(name) {
        return decodeURIComponent(Qt.resolvedUrl("scripts/" + name).toString().replace(/^file:\/\//, ""));
    }

    // Pipeline steps (see buildPipeline). Each takes an image index; the
    // image is "$qss_dir/<i>.png" and "$qss_dir/<i>.out" holds where it was
    // saved. Results are collected in qss_* variables for qss_notify.
    // qss_share shares the saved file when there is one; with temp it shares
    // from the scratch dir, and kdeconnectd reads the file asynchronously, so
    // qss_linger waits a moment before the EXIT trap deletes the dir.
    readonly property string pipelineFns: `
qss_ocr_ok=; qss_ocr_copied=; qss_ncap=0; qss_nsaved=0; qss_nshared=0; qss_copied=; qss_save_err=; qss_dev=; qss_paths=; qss_npaths=0; qss_path_err=
qss_share_nodev=; qss_share_err=; qss_shared_tmp=; qss_lensed=; qss_lens_err=; qss_fmt_err=; qss_copied_png=
qss_has() { [ -s "$qss_dir/$1.png" ]; }
qss_path() {
    if [ -s "$qss_dir/$1.out" ]; then cat "$qss_dir/$1.out"
    elif [ -s "$(qss_conv_path "$1")" ]; then qss_conv_path "$1"
    else printf '%s' "$qss_dir/$1.png"; fi
}
qss_capture() {
    qss_i=$1; shift
    # With freeze the stills are what the overlay shows: cut the shot from
    # them (no live cursor, no hide, no wait). Else, or if that fails: grim,
    # with the live cursor hidden when it doesn't belong ($qss_cap_hide)
    if [ -n "$qss_still" ] && qss_still_cap "$qss_dir/$qss_i.png" "$@"; then qss_ncap=$((qss_ncap + 1)); return 0; fi
    [ -z "$qss_cap_hide" ] || qss_cursor_hide settle
    if timeout 5 grim -l 1 "$@" "$qss_dir/$qss_i.png"; then qss_ncap=$((qss_ncap + 1)); else rm -f "$qss_dir/$qss_i.png"; return 1; fi
}
# qss_still_cap OUT (-g "X,Y WxH" | -o NAME): the area from the stills
# ($qss_still/$qss_still_pre-NAME.ppm: c = at the key press, with the
# cursor; n = later, clean; monitors in $qss_mons: "NAME X Y W H" lines),
# plus the clean patch over the cursor ($qss_patch "X Y W H", only on c)
# when the cursor is hidden. Only for
# scale 1 monitors (still pixels = layout pixels); else it returns 1 and
# grim captures the overlay as before. Area outside every monitor stays
# transparent.
qss_still_cap() {
    qss_o=$1; shift
    case $1 in
        -o) qss_r=$(printf '%s\n' "$qss_mons" | while read -r n x y w h; do [ "$n" = "$2" ] && echo "$x $y $w $h"; done) ;;
        -g) qss_r=$(printf '%s' "$2" | tr ',x' '  ') ;;
        *) return 1 ;;
    esac
    set -- $qss_r
    [ $# -eq 4 ] || return 1
    qss_rx=$1; qss_ry=$2; qss_rw=$3; qss_rh=$4
    [ "$qss_rw" -gt 0 ] && [ "$qss_rh" -gt 0 ] || return 1
    qss_find_im || return 1
    set -- -size "\${qss_rw}x\${qss_rh}" xc:none
    qss_cov=0
    while read -r n x y w h; do
        [ -n "$n" ] || continue
        qss_x1=$((qss_rx > x ? qss_rx : x)); qss_y1=$((qss_ry > y ? qss_ry : y))
        qss_x2=$((qss_rx + qss_rw < x + w ? qss_rx + qss_rw : x + w)); qss_y2=$((qss_ry + qss_rh < y + h ? qss_ry + qss_rh : y + h))
        [ "$qss_x1" -lt "$qss_x2" ] && [ "$qss_y1" -lt "$qss_y2" ] || continue
        qss_f="$qss_still/$qss_still_pre-$n.ppm"
        { read -r qss_m; read -r qss_d; } 2>/dev/null < "$qss_f" || return 1
        [ "$qss_d" = "$w $h" ] || return 1
        set -- "$@" "(" "$qss_f" -crop "$((qss_x2 - qss_x1))x$((qss_y2 - qss_y1))+$((qss_x1 - x))+$((qss_y1 - y))" +repage ")" \
            -geometry "+$((qss_x1 - qss_rx))+$((qss_y1 - qss_ry))" -composite
        qss_cov=$((qss_cov + (qss_x2 - qss_x1) * (qss_y2 - qss_y1)))
    done <<EOF
$qss_mons
EOF
    [ "$qss_cov" -gt 0 ] || return 1
    if [ -n "$qss_patch" ]; then
        read -r qss_px qss_py qss_pw qss_ph <<EOF
$qss_patch
EOF
        qss_px=$((qss_px - qss_rx)); qss_py=$((qss_py - qss_ry))
        # Only if the patch touches the area
        if [ "$qss_px" -lt "$qss_rw" ] && [ "$qss_py" -lt "$qss_rh" ] && [ $((qss_px + qss_pw)) -gt 0 ] && [ $((qss_py + qss_ph)) -gt 0 ]; then
            [ "$qss_px" -lt 0 ] || qss_px="+$qss_px"; [ "$qss_py" -lt 0 ] || qss_py="+$qss_py"
            set -- "$@" "$qss_still/patch.ppm" -geometry "$qss_px$qss_py" -composite
        fi
    fi
    [ "$qss_cov" -eq $((qss_rw * qss_rh)) ] && set -- "$@" -alpha off
    timeout 30 "$qss_im" "$@" -define png:compression-level=1 "PNG:$qss_o" 2>/dev/null && [ -s "$qss_o" ]
}
# qss_png_size FILE: set qss_iw and qss_ih from the PNG header (IHDR).
qss_png_size() {
    set -- $(od -An -tu1 -j16 -N8 "$1" 2>/dev/null)
    [ $# -eq 8 ] || return 1
    qss_iw=$(( ($1 << 24) + ($2 << 16) + ($3 << 8) + $4 )); qss_ih=$(( ($5 << 24) + ($6 << 16) + ($7 << 8) + $8 ))
    [ "$qss_iw" -gt 0 ] && [ "$qss_ih" -gt 0 ]
}
# qss_upscale I: make image I $qss_up_scale times bigger with upscayl-bin
# (Real-ESRGAN): always, or in auto mode only when its short side is under
# $qss_up_min pixels. upscayl-bin exits 0 even with a missing model, so the
# model file and the result's size are checked. On any failure the image
# stays as it was and qss_up_err says why.
qss_nup=0; qss_up_err=
qss_upscale() {
    qss_has "$1" || return 0
    qss_png_size "$qss_dir/$1.png" || return 0
    if [ "$qss_up_mode" = auto ]; then
        qss_ue=$qss_iw; [ "$qss_ih" -ge "$qss_ue" ] || qss_ue=$qss_ih
        [ "$qss_ue" -lt "$qss_up_min" ] || return 0
    fi
    qss_uw=$((qss_iw * qss_up_scale)); qss_uh=$((qss_ih * qss_up_scale))
    qss_ub=$qss_up_bin; qss_um=$qss_up_models
    case "$qss_ub" in "~/"*) qss_ub="$HOME/\${qss_ub#"~/"}" ;; esac
    case "$qss_um" in "~/"*) qss_um="$HOME/\${qss_um#"~/"}" ;; esac
    [ -n "$qss_ub" ] || qss_ub=$(command -v upscayl-bin) || { qss_up_err="upscayl-bin not found (install upscayl-ncnn)"; return 0; }
    [ -x "$qss_ub" ] || { qss_up_err="cannot run $qss_ub"; return 0; }
    if [ -z "$qss_um" ]; then
        qss_ud=$(dirname -- "$(readlink -f -- "$qss_ub")")
        for qss_x in "$qss_ud/../share/models" "$qss_ud/../models"; do
            if [ -d "$qss_x" ]; then qss_um=$(readlink -f -- "$qss_x"); break; fi
        done
    fi
    qss_umn=$qss_up_model
    if [ -z "$qss_umn" ]; then
        for qss_x in realesrgan-x4plus upscayl-standard-4x; do
            if [ -s "$qss_um/$qss_x.param" ]; then qss_umn=$qss_x; break; fi
        done
    fi
    if [ -z "$qss_umn" ] || [ ! -s "$qss_um/$qss_umn.param" ]; then
        qss_up_err="model \${qss_umn:-realesrgan-x4plus} not found in \${qss_um:-the models folder}"; return 0
    fi
    qss_uo="$qss_dir/$1.up.png"
    if timeout 120 "$qss_ub" -i "$qss_dir/$1.png" -o "$qss_uo" -s "$qss_up_scale" -n "$qss_umn" -m "$qss_um" -f png >/dev/null 2>&1 \\
        && qss_png_size "$qss_uo" && [ "$qss_iw" -eq "$qss_uw" ] && [ "$qss_ih" -eq "$qss_uh" ]; then
        mv -f "$qss_uo" "$qss_dir/$1.png"; qss_nup=$((qss_nup + 1))
    else
        rm -f "$qss_uo"; qss_up_err="upscayl-bin failed"
    fi
}
# qss_annotate I FILE: draw the overlay's shapes (JSON in FILE, deleted
# after) into image I (qss-edit; a
# build in the repo wins over PATH). On failure the image stays as it was
# and qss_edit_err says why.
qss_edit_err=
qss_annotate() {
    qss_annotate_run "$@"
    rm -f "$2"
}
qss_annotate_run() {
    qss_has "$1" || return 0
    qss_eb=$qss_edit_bin
    [ -x "$qss_eb" ] || qss_eb=$(command -v qss-edit) || { qss_edit_err="qss-edit not found (cargo build --release)"; return 0; }
    qss_x=$("$qss_eb" "$qss_dir/$1.png" - < "$2" 2>&1) || qss_edit_err="\${qss_x:-qss-edit failed}"
}
# qss_corner_size I RADIUS W: note image I's corner radius in $qss_dir/I.corner,
# in image pixels. RADIUS is at the screen's size, where the image is W
# wide (it is bigger upscaled or on a scaled monitor); "N%" stays as it is.
qss_corner_size() {
    qss_has "$1" || return 0
    case "$2" in
        *%) echo "$2" > "$qss_dir/$1.corner" ;;
        *) qss_png_size "$qss_dir/$1.png" && echo $((($2 * qss_iw + $3 / 2) / $3)) > "$qss_dir/$1.corner" ;;
    esac
}
# qss_corners I: cut image I's corners round (qss-edit --corners). The square
# image stays as I.square.png, for OCR. For a type without transparency
# ($qss_corner_fill set), I.fill holds the colour qss_convert puts behind
# them. On failure the image stays square and qss_corner_err says why.
qss_corner_err=
qss_corners() {
    qss_has "$1" && [ -s "$qss_dir/$1.corner" ] || return 0
    qss_eb=$qss_edit_bin
    [ -x "$qss_eb" ] || qss_eb=$(command -v qss-edit) || { qss_corner_err="qss-edit not found (cargo build --release)"; return 0; }
    # A link is enough: qss-edit writes a new file
    ln -f "$qss_dir/$1.png" "$qss_dir/$1.square.png"
    qss_x=$("$qss_eb" --corners "$qss_dir/$1.png" "$(cat "$qss_dir/$1.corner")" 2>&1) || { qss_corner_err="\${qss_x:-qss-edit failed}"; return 0; }
    case "$qss_corner_fill" in
        "") ;;
        dynamic) echo "$qss_x" > "$qss_dir/$1.fill" ;;
        *) echo "$qss_corner_fill" > "$qss_dir/$1.fill" ;;
    esac
}
qss_edit() {
    qss_has "$1" || return 0
    qss_f="$qss_dir/$1.png"; qss_s="$qss_dir/$1.saved.png"
    QSS_COPY="$qss_dir/$1.copied.png"; export QSS_COPY
    satty --filename "$qss_f" --output-filename "$qss_s" --early-exit --init-tool brush \\
        --actions-on-enter save-to-clipboard --copy-command 'tee "$QSS_COPY" | wl-copy --type image/png'
    if [ -s "$qss_s" ] && { [ ! -s "$QSS_COPY" ] || [ "$qss_s" -nt "$QSS_COPY" ]; }; then mv -f "$qss_s" "$qss_f"
    elif [ -s "$QSS_COPY" ]; then mv -f "$QSS_COPY" "$qss_f"
    else rm -f "$qss_f"; fi
    rm -f "$qss_s" "$QSS_COPY"
}
# qss_clip_png I: set qss_cl to a PNG of image I, for the clipboard and image
# search. With $qss_strip it has no metadata (the PNG result if the type is
# PNG, else a quick stripped PNG).
qss_clip_png() {
    qss_cl="$qss_dir/$1.png"
    [ -n "$qss_strip" ] || return 0
    if [ "$qss_fmt" = PNG ] && qss_conv "$1"; then qss_cl=$(qss_conv_path "$1")
    elif qss_find_im && timeout 30 "$qss_im" "$qss_dir/$1.png" -strip -quality 10 "PNG:$qss_dir/$1.clip.png" >/dev/null 2>&1; then
        qss_cl="$qss_dir/$1.clip.png"
    fi
}
# qss_copy I DEST: put image I on the clipboard in every form apps paste.
# Apps only take the types they know, and most only know image/png (a JPEG
# or WebP alone pastes nothing in Chromium/Electron apps such as Discord).
# qss-copy offers them all at once: the chosen type, a PNG, and the file
# itself (a copy kept like qss_keep, named like DEST), which apps that take
# files (Discord, browsers, file managers) attach in the chosen type.
# Without qss-copy: just the PNG, with wl-copy.
qss_copy() {
    qss_has "$1" || return 0
    qss_clip_png "$1"
    [ -x "$qss_copy_bin" ] || qss_copy_bin=$(command -v qss-copy) || qss_copy_bin=
    if [ -n "$qss_copy_bin" ]; then
        qss_ci=
        if [ "$qss_fmt" != PNG ] && qss_conv "$1"; then qss_ci="$qss_mime=$(qss_conv_path "$1")"; fi
        qss_keep "$1" "$2" || qss_p=
        set -- "image/png=$qss_cl"
        [ -z "$qss_ci" ] || set -- "$qss_ci" "$@"
        [ -z "$qss_p" ] || set -- "$@" --uri "$qss_p"
        if "$qss_copy_bin" "$@"; then qss_copied=1; return 0; fi
    fi
    if wl-copy --type image/png < "$qss_cl"; then qss_copied=1; qss_copied_png=1; fi
}
# qss_keep I DEST: copy image I (in $qss_fmt, or PNG if that
# can't be written) to a per-user folder in /tmp that outlives the scratch
# dir, named like DEST would be. Sets qss_p to the new path (no subshell,
# so qss_conv can still set qss_fmt_err).
qss_keep() {
    qss_p=
    qss_kd="\${TMPDIR:-/tmp}/qsshot-$(id -u)"
    mkdir -p -m 700 "$qss_kd" 2>/dev/null
    # Refuse a folder someone else made (or a symlink planted in /tmp)
    { [ -d "$qss_kd" ] && [ ! -L "$qss_kd" ] && [ -O "$qss_kd" ]; } || return 1
    # Every copied image keeps a file here (for pasting it as a file), so
    # drop ones older than a day
    find "$qss_kd" -maxdepth 1 -type f -mmin +1440 -delete 2>/dev/null
    qss_n=$(basename -- "$2")
    if qss_conv "$1"; then qss_src=$(qss_conv_path "$1")
    else qss_src="$qss_dir/$1.png"; qss_n="\${qss_n%.*}.png"; fi
    cp -f "$qss_src" "$qss_kd/$qss_n" && qss_p="$qss_kd/$qss_n"
}
# qss_copy_path I DEST [I DEST ...]: put the files' paths on the clipboard as
# text, one per line: the saved file, else (Temp, or saving failed) a kept copy.
qss_copy_path() {
    while [ $# -ge 2 ]; do
        if qss_has "$1"; then
            if [ -s "$qss_dir/$1.out" ]; then qss_p=$(cat "$qss_dir/$1.out")
            else qss_keep "$1" "$2" || qss_p=; fi
            if [ -z "$qss_p" ]; then qss_path_err=1
            else
                qss_paths="\${qss_paths:+$qss_paths
}$qss_p"; qss_npaths=$((qss_npaths + 1))
            fi
        fi
        shift 2
    done
    [ -n "$qss_paths" ] || return 0
    printf '%s' "$qss_paths" | wl-copy --type text/plain && qss_copied=path
}
# qss_copy_qr TEXT...: put QR codes' texts on the clipboard, one entry
# each, with a pause so a clipboard history sees every one
qss_copy_qr() {
    while [ $# -gt 0 ]; do
        printf '%s' "$1" | wl-copy --type text/plain && qss_copied=qr
        shift
        [ $# -eq 0 ] || sleep 0.3
    done
}
qss_lens_restore() {
    # Nothing to put back if no engine needed a paste (no hold ran)
    [ -n "$qss_lens_pid" ] || return 0
    qss_r=$qss_paths; [ "$qss_copied" != link ] || qss_r=$qss_links
    [ -n "$qss_r" ] || return 0
    qss_lens_wait; printf '%s' "$qss_r" | wl-copy --type text/plain
}
# qss_convert SRC DST: write SRC in format $qss_fmt with ImageMagick 7
# (magick) or 6 (convert). The "FMT:" prefix picks the coder, whatever the
# file is called. With $qss_strip, -strip drops all metadata (EXIF, XMP,
# comments, profiles, and the dates ImageMagick itself writes into PNGs).
# A SRC with rounded corners has its fill colour in "<SRC minus .png>.fill"
# when the type has no transparency. Fails if no ImageMagick is installed.
qss_im=
qss_find_im() { [ -n "$qss_im" ] || qss_im=$(command -v magick || command -v convert); }
qss_convert() {
    qss_find_im || return 1
    qss_sx=; [ -z "$qss_strip" ] || qss_sx=-strip
    [ ! -s "\${1%.png}.fill" ] || qss_sx="$qss_sx -background $(cat "\${1%.png}.fill") -alpha remove -alpha off"
    # PNG with shrink on: fast zlib level 1 like grim (quality 15) unless
    # set; qss_shrink squeezes it afterwards, off the clipboard's path.
    # Without shrink, ImageMagick's default level keeps the file small.
    qss_q=$qss_quality
    if [ "$qss_q" -eq 0 ] && [ "$qss_fmt" = PNG ] && [ -n "$qss_opt" ]; then qss_q=15; fi
    if [ "$qss_q" -gt 0 ]; then timeout 60 "$qss_im" "$1" $qss_sx -quality "$qss_q" "$qss_fmt:$2"
    else timeout 60 "$qss_im" "$1" $qss_sx "$qss_fmt:$2"; fi
}
# qss_same A B: true if A and B decode to exactly the same pixels.
qss_same() {
    case "$qss_im" in
        */magick) qss_ae=$(timeout 60 "$qss_im" compare -metric AE "$1" "$2" null: 2>&1) ;;
        *) qss_ae=$(timeout 60 compare -metric AE "$1" "$2" null: 2>&1) ;;
    esac || return 1
    case "$qss_ae" in 0|"0 "*) return 0 ;; *) return 1 ;; esac
}
# qss_shrink FILE: with $qss_opt, make FILE (type $qss_fmt) smaller without
# changing a single pixel. Tries a few lossless encodings at once and keeps
# the smallest, only if it is smaller than FILE and qss_same says every pixel
# matches. Otherwise FILE stays exactly as it was, so it is never bigger.
#   PNG:  oxipng if installed (it tries every filter and wins), else
#         ImageMagick at zlib level 9
#   TIFF: Zip and LZW with a predictor (the default is no compression)
#   JPEG: jpegtran -optimize -progressive if installed (rewrites the coding
#         only; the image data is untouched)
# Other types (lossy WebP/AVIF/HEIC/JXL, QOI, BMP, ...) have no lossless
# re-encode, so they are left alone.
qss_sz0=0; qss_sz1=0
qss_shrink() {
    [ -n "$qss_opt" ] && qss_find_im || return 0
    qss_b=$1; qss_pids=
    qss_sx=; [ -z "$qss_strip" ] || qss_sx=-strip
    case "$qss_fmt" in
        PNG)
            if command -v oxipng >/dev/null 2>&1; then
                timeout 60 oxipng -q -o 2 --out "$qss_b.c1" "$qss_b" >/dev/null 2>&1 & qss_pids="$qss_pids $!"
            else
                timeout 60 "$qss_im" "$qss_b" $qss_sx -quality 95 "PNG:$qss_b.c1" >/dev/null 2>&1 & qss_pids="$qss_pids $!"
            fi ;;
        TIFF)
            timeout 60 "$qss_im" "$qss_b" $qss_sx -compress Zip -define tiff:predictor=2 "TIFF:$qss_b.c1" >/dev/null 2>&1 & qss_pids="$qss_pids $!"
            timeout 60 "$qss_im" "$qss_b" $qss_sx -compress LZW -define tiff:predictor=2 "TIFF:$qss_b.c2" >/dev/null 2>&1 & qss_pids="$qss_pids $!" ;;
        JPEG)
            if command -v jpegtran >/dev/null 2>&1; then
                qss_cp=all; [ -z "$qss_strip" ] || qss_cp=none
                timeout 60 jpegtran -optimize -progressive -copy "$qss_cp" -outfile "$qss_b.c1" "$qss_b" >/dev/null 2>&1 & qss_pids="$qss_pids $!"
            fi ;;
    esac
    [ -n "$qss_pids" ] || return 0
    # Only these jobs: a plain "wait" would also wait for Lens's wl-copy
    wait $qss_pids
    qss_bs=$(wc -c < "$qss_b"); qss_sz0=$((qss_sz0 + qss_bs)); qss_best=
    for qss_x in "$qss_b.c1" "$qss_b.c2"; do
        [ -s "$qss_x" ] || continue
        qss_xs=$(wc -c < "$qss_x")
        if [ "$qss_xs" -lt "$qss_bs" ] && qss_same "$qss_b" "$qss_x"; then qss_best=$qss_x; qss_bs=$qss_xs; fi
    done
    [ -z "$qss_best" ] || mv -f "$qss_best" "$qss_b"
    rm -f "$qss_b.c1" "$qss_b.c2"
    qss_sz1=$((qss_sz1 + qss_bs))
}
# qss_conv I: make image I (after editing) in $qss_fmt, once (stripped if
# asked); later calls reuse the result. For PNG with neither strip
# nor shrink on there is nothing to do, so it fails and callers use the
# capture as it is. It also fails when the format can't be written; then
# callers use the PNG and qss_fmt_err tells the user.
qss_conv_path() { printf '%s' "$qss_dir/conv-$1.$qss_ext"; }
qss_conv() {
    if [ "$qss_fmt" = PNG ] && [ -z "$qss_strip$qss_opt" ]; then return 1; fi
    [ ! -e "$qss_dir/$1.convfail" ] || return 1
    [ ! -s "$(qss_conv_path "$1")" ] || return 0
    # PNG without strip: a copy of the capture itself, for qss_shrink_img,
    # so the result can only get smaller than what grim wrote
    if [ "$qss_fmt" = PNG ] && [ -z "$qss_strip" ]; then cp -f "$qss_dir/$1.png" "$qss_dir/$1.tmp"
    else qss_convert "$qss_dir/$1.png" "$qss_dir/$1.tmp" >/dev/null 2>&1; fi && [ -s "$qss_dir/$1.tmp" ] && {
        mv -f "$qss_dir/$1.tmp" "$(qss_conv_path "$1")"; return 0
    }
    rm -f "$qss_dir/$1.tmp"; : > "$qss_dir/$1.convfail"
    [ "$qss_fmt" = PNG ] || qss_fmt_err=1
    return 1
}
# qss_shrink_img I: shrink image I's converted file in place, once. A
# separate step after the clipboard copy (wl-copy has read the file by then),
# so the clipboard doesn't wait for it.
qss_shrink_img() {
    qss_has "$1" || return 0
    [ ! -e "$qss_dir/$1.shrunk" ] || return 0
    : > "$qss_dir/$1.shrunk"
    if qss_conv "$1"; then qss_shrink "$(qss_conv_path "$1")"; fi
}
# qss_save I DEST: save image I as DEST in $qss_fmt. If the format can't be
# written, saves "<DEST minus extension>.png" instead.
qss_save() {
    qss_has "$1" || return 0
    mkdir -p "$(dirname -- "$2")" || { qss_save_err=1; return 0; }
    if qss_conv "$1"; then qss_src=$(qss_conv_path "$1"); qss_dest=$2
    elif [ "$qss_fmt" = PNG ]; then qss_src="$qss_dir/$1.png"; qss_dest=$2
    else qss_src="$qss_dir/$1.png"; qss_dest="\${2%.*}.png"; fi
    if cp -f "$qss_src" "$qss_dest"; then
        printf '%s' "$qss_dest" > "$qss_dir/$1.out"; qss_nsaved=$((qss_nsaved + 1))
    else qss_save_err=1; fi
}
qss_share() {
    qss_has "$1" || return 0
    # With temp nothing is saved: send the image in the chosen type anyway
    qss_conv "$1" || :
    if [ -z "$qss_dev" ]; then
        qss_dev=$(timeout 5 kdeconnect-cli -a --id-only 2>/dev/null | head -n 1)
        [ -n "$qss_dev" ] || qss_dev=none
    fi
    if [ "$qss_dev" = none ]; then qss_share_nodev=1; return 0; fi
    qss_p=$(qss_path "$1")
    if timeout 10 kdeconnect-cli -d "$qss_dev" --share "$qss_p" >/dev/null 2>&1; then
        qss_nshared=$((qss_nshared + 1))
        case "$qss_p" in "$qss_dir"/*) qss_shared_tmp=1 ;; esac
    else qss_share_err=1; fi
}
qss_share_clipboard() {
    [ "$qss_nshared" -gt 0 ] || return 0
    sleep 0.2; timeout 5 kdeconnect-cli -d "$qss_dev" --send-clipboard >/dev/null 2>&1
}
# qss_lens_image I [PAGE TEMPLATE NAME]...: image search for image I. An
# engine with a TEMPLATE searches by the uploaded link ($qss_link) when
# there is one; the rest open PAGE, where you paste the image.
# The image goes to other sites: qss_clip_png strips its metadata if asked
qss_lens_paste_names=; qss_lens_link_names=
qss_lens_image() {
    qss_has "$1" || return 0
    qss_clip_png "$1"
    qss_l=$qss_cl
    shift
    qss_lurls=; qss_lnp=0; qss_ph='{url}'
    qss_lenc=; [ -z "$qss_link" ] || qss_lenc=$(qss_urlenc "$qss_link")
    while [ $# -ge 3 ]; do
        if [ -n "$2" ] && [ -n "$qss_lenc" ]; then
            qss_lu="\${2%%"$qss_ph"*}$qss_lenc\${2#*"$qss_ph"}"
            qss_lens_link_names="\${qss_lens_link_names:+$qss_lens_link_names, }$3"
        else
            qss_lu=$1; qss_lnp=$((qss_lnp + 1))
            qss_lens_paste_names="\${qss_lens_paste_names:+$qss_lens_paste_names, }$3"
        fi
        qss_lurls="\${qss_lurls:+$qss_lurls
}$qss_lu"
        shift 3
    done
    if qss_lens "$qss_l" "$qss_lnp" "$qss_lurls"; then qss_lensed=1; else qss_lens_err=1; fi
}
qss_note() { if [ -n "$qss_body" ]; then qss_body="$qss_body
$1"; else qss_body=$1; fi; }
qss_notify() {
    qss_title=; qss_body=
    if [ "$qss_nsaved" -gt 1 ]; then qss_title="$qss_nsaved Screenshots Saved"; qss_note "Saved to $qss_pics"
    elif [ "$qss_nsaved" -eq 1 ]; then qss_title="Screenshot Saved"; qss_note "Saved to $qss_pics"; fi
    if [ "$qss_fmt" != PNG ] && { [ "$qss_nsaved" -gt 0 ] || { [ -n "$qss_copied" ] && [ "$qss_copied" != qr ] && [ -z "$qss_ocr_copied" ]; }; }; then
        if [ "$qss_nsaved" -eq 0 ] && [ -n "$qss_copied_png" ]; then qss_note "Copied as PNG: qss-copy not found (cargo build --release)"
        elif [ -n "$qss_fmt_err" ]; then if qss_find_im; then qss_note "PNG used: ImageMagick could not write $qss_fmt"; else qss_note "PNG used: ImageMagick is not installed (needed for $qss_fmt)"; fi
        else qss_note "File type: $qss_ext"; fi
    fi
    if [ -n "$qss_save_err" ]; then qss_note "Could not save to $qss_pics"; fi
    if [ "$qss_nup" -gt 1 ]; then qss_note "$qss_nup images upscaled \${qss_up_scale}x"
    elif [ "$qss_nup" -eq 1 ]; then qss_note "Upscaled \${qss_up_scale}x"; fi
    if [ -n "$qss_up_err" ]; then qss_note "Not upscaled: $qss_up_err"; fi
    if [ -n "$qss_corner_err" ]; then qss_note "Corners not rounded: $qss_corner_err"; fi
    if [ -n "$qss_edit_err" ]; then qss_note "Drawings not added: $qss_edit_err"; fi
    if [ "$qss_sz1" -lt "$qss_sz0" ]; then
        qss_note "Shrunk losslessly: $(( (qss_sz0 - qss_sz1) * 100 / qss_sz0 ))% smaller ($((qss_sz0 / 1024)) KB → $((qss_sz1 / 1024)) KB)"
    fi
    # OCR already showed its own "Text copied" preview, and the image is no
    # longer on the clipboard, so say nothing about the clipboard here
    if [ -n "$qss_ocr_copied" ]; then :
    elif [ -n "$qss_path_err" ] && [ -z "$qss_copied" ]; then qss_note "Path not copied: could not keep the file in \${TMPDIR:-/tmp}"
    elif [ "$qss_copied" = link ]; then
        if [ "$qss_nlinks" -gt 1 ]; then qss_note "$qss_nlinks links copied to clipboard"; else qss_note "Link copied to clipboard"; fi
        [ -n "$qss_title" ] || qss_title="Screenshot Uploaded"
    elif [ "$qss_copied" = qr ]; then
        qss_note "QR code text copied to clipboard"
        [ -n "$qss_title" ] || qss_title="QR Code Copied"
    elif [ "$qss_copied" = path ]; then
        if [ "$qss_npaths" -gt 1 ]; then qss_note "$qss_npaths paths copied to clipboard"; else qss_note "Path copied to clipboard"; fi
        [ -n "$qss_title" ] || qss_title="Screenshot Path Copied"
    elif [ -n "$qss_copied" ]; then
        if [ "$qss_ncap" -gt 1 ]; then qss_note "Focused monitor copied to clipboard"; else qss_note "Copied to clipboard"; fi
        [ -n "$qss_title" ] || qss_title="Screenshot Copied"
    fi
    if [ "$qss_nshared" -gt 1 ]; then qss_note "$qss_nshared sent to phone"
    elif [ "$qss_nshared" -eq 1 ]; then qss_note "Sent to phone"; fi
    if [ -n "$qss_share_nodev" ]; then qss_note "Not shared: no reachable KDE Connect device"; fi
    if [ -n "$qss_share_err" ]; then qss_note "Sharing to phone failed"; fi
    if [ "$qss_nlinks" -gt 0 ]; then
        [ -n "$qss_title" ] || qss_title="Screenshot Uploaded"
        if [ "$qss_nlinks" -gt 1 ]; then qss_note "$qss_nlinks uploaded, links expire in $qss_expiry:"; else qss_note "Uploaded, link expires in $qss_expiry:"; fi
        qss_note "$qss_links"
    fi
    if [ -n "$qss_upload_err" ]; then qss_note "Upload failed: $qss_upload_err"; fi
    if [ -n "$qss_lensed" ]; then
        [ -z "$qss_lens_link_names" ] || qss_note "Image search by link: $qss_lens_link_names"
        [ -z "$qss_lens_paste_names" ] || qss_note "Image search opened ($qss_lens_paste_names): press Ctrl+V in each"
    fi
    if [ -n "$qss_lens_err" ]; then qss_note "Could not open image search"; fi
    # A prefilled page shows itself; only say so when a paste is needed
    if [ -n "$qss_translated" ] && [ -n "$qss_tr_paste" ]; then qss_note "$qss_tr_name opened: press Ctrl+V to translate the text"; fi
    if [ -n "$qss_tr_err" ]; then qss_note "Could not open $qss_tr_name"; fi
    [ -n "$qss_body" ] || return 0
    [ -n "$qss_title" ] || qss_title="Screenshot"
    if [ -s "$qss_dir/$qss_focus.out" ]; then
        qss_p=$(cat "$qss_dir/$qss_focus.out")
        notify-send -a qsshot -i "$qss_p" -h "string:image-path:$qss_p" "$qss_title" "$qss_body"
    else notify-send -a qsshot "$qss_title" "$qss_body"; fi
}
qss_linger() { if [ -n "$qss_shared_tmp" ]; then sleep 3; fi; }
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
            for (const k of theme.cornersAppliesTo) {
                if (root.cornerKinds.indexOf(k) === -1)
                    console.warn("qsshot: unknown name in [corners] appliesTo:", k);
            }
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
        stillProcess.command = ["sh", "-c", `qss_mons=${shellEscape(monitorTable())}\nearly=${shellEscape(Quickshell.env("QSS_EARLY") || "")}\n` + root.stillCmd(outs)];
        stillProcess.running = true;
    }

    // "NAME X Y W H" per monitor, in layout coordinates, for the shell
    function monitorTable() {
        return Quickshell.screens.map((sc) => `${sc.name} ${sc.x} ${sc.y} ${sc.width} ${sc.height}`).join("\n");
    }

    // The stills (scripts/stills.sh: c- at the key press with the cursor,
    // n- later without it, patch.ppm and its box in "result"). Usually the
    // launcher started it the moment the key was pressed ($early,
    // QSS_EARLY: freeze first), so it ran while Quickshell loaded and this
    // only waits for it; else it runs here. Prints "DIR [X Y W H]" (the
    // patch box). A detached cleaner deletes the stills once quickshell
    // ($PPID) is gone.
    function stillCmd(outs) {
        return `
r=\${XDG_RUNTIME_DIR:-/tmp}
# Stills left by a run that was killed before its cleaner could start
find "$r" -maxdepth 1 -name 'qsshot-still.*' -user "$(id -u)" -mmin +10 -exec rm -rf {} + 2>/dev/null
d=
# The launcher's stills: our own folder, named as it names them
case "\${early##*/}" in
    qsshot-still.*) [ -d "$early" ] && [ ! -L "$early" ] && [ -O "$early" ] && [ "\${early%/*}" = "$r" ] && d=$early && : > "$d/claimed" || d= ;;
esac
qss_keep=
trap '[ -n "$qss_keep" ] || rm -rf "$d"' EXIT; trap 'exit 130' HUP INT TERM
if [ -n "$d" ]; then
    # Up to 1.6 s of cursor hiding, plus grabs
    i=0; while [ ! -e "$d/done" ] && [ ! -e "$d/failed" ] && [ $i -lt 400 ]; do sleep 0.02; i=$((i + 1)); done
fi
if [ -z "$d" ] || [ ! -e "$d/done" ]; then
    [ -z "$d" ] || rm -rf "$d"
    d=$(mktemp -d "$r/qsshot-still.XXXXXX") || exit 1
    printf '%s\n' "$qss_mons" > "$d/mons"
    sh ${shellEscape(scriptPath("stills.sh"))} "$d"
fi
[ -e "$d/done" ] || exit 1
for o in ${outs}; do [ -s "$d/c-$o.ppm" ] && [ -s "$d/n-$o.ppm" ] || exit 1; done
# Quickshell kills its children on exit, so the cleaner runs detached
setsid -f sh -c 'while kill -0 "$1" 2>/dev/null; do sleep 1; done; rm -rf "$2"' sh "$PPID" "$d" </dev/null >/dev/null 2>&1 && qss_keep=1
echo "$d $(cat "$d/result" 2>/dev/null)"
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
            console.error("qsshot: screencopy never produced a frame; exiting.");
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
        areas: root.detectOn ? root.detectAreas : []
        hoverOn: root.detectOn && root.mode === "region" && !root.editing && !root.picking && !root.capturing
        snapOn: root.theme.regionSnap
    }

    // Detection: qss-detect reads the clean stills (n-, no cursor) once
    // they exist, in the background (~50 ms a 1080p monitor); the overlay
    // never waits for it. A build in the repo wins over PATH.
    onStillDirChanged: startDetect()
    onDetectOnChanged: startDetect()

    function startDetect() {
        if (!detectOn || !stillDir || detectStarted)
            return;
        detectStarted = true;
        const args = [];
        // (--motion: the key-press still c- is about a second older than
        // the clean n-; what moved between them is a playing video)
        for (const sc of Quickshell.screens)
            args.push(stillDir + "/n-" + sc.name + ".ppm", stillDir + "/c-" + sc.name + ".ppm", String(sc.x), String(sc.y), String(sc.width), String(sc.height));
        detectLines = [];
        // (--windows: Hyprland's windows on show are areas too)
        detectProcess.command = ["sh", "-c", 'b=$1; shift; [ -x "$b" ] || b=$(command -v qss-detect) || exit 127; exec "$b" "$@"', "sh", root.detectLocalBin, "--windows", "--motion"].concat(args);
        detectProcess.running = true;
    }

    Process {
        id: detectProcess

        stdout: SplitParser {
            onRead: (line) => {
                const f = line.trim().split(/\s+/);
                const n = f.slice(1).map(Number);
                if (f.length === 5 && n.every((v) => isFinite(v)) && n[2] > 0 && n[3] > 0)
                    root.detectLines.push({ "kind": f[0], "x": n[0], "y": n[1], "w": n[2], "h": n[3] });
            }
        }
        onExited: (code) => {
            if (code !== 0)
                console.warn("qsshot: qss-detect failed (" + code + "); detection is off");
            root.detectAreas = root.detectLines.slice().sort((a, b) => a.w * a.h - b.w * b.h);
            root.detectLines = [];
        }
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
                if (line === "qss:captured") {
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
        id: qrProcess

        property bool live: false

        // Prints only when it worked
        stdout: StdioCollector {
            onStreamFinished: {
                if (this.text)
                    root.qrScanned(this.text);
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                if (this.text.trim())
                    console.warn(this.text);
            }
        }
        onExited: (code) => {
            if (code === 3 && !live)
                Qt.callLater(root.scanQr, true);
            else if (code !== 0)
                root.qrScanned("");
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
            WlrLayershell.namespace: "qsshot"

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
            // The c- still (key press), with the patch over the cursor for
            // Hide; Hide without a patch (moving content): the n- still
            showWith: root.showCursor || !!root.patchRect
            showPatch: !root.showCursor && !!root.patchRect
            useScreencopy: root.stillsDone && !root.stillDir
            // Hyprland's monitor data (positions) loads a moment after start
            extraReady: root.cornersReady && hyprMonitor !== null && hyprMonitor.lastIpcObject !== null && hyprMonitor.lastIpcObject.x !== undefined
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
                    else if (root.qrPrompting)
                        root.cancelQr();
                    else if (root.qrScanning)
                        return ;
                    else if (root.editing && root.editTyping)
                        root.commitTyping();
                    else if (root.editing && root.editColourOpen)
                        root.editColourOpen = false;
                    else if (root.editing && root.editSizeOpen)
                        root.editSizeOpen = false;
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

            // QR prompt keys (same reason as above)
            Shortcut {
                sequence: "1"
                enabled: root.qrPrompting
                onActivated: root.chooseQr(1)
            }

            Shortcut {
                sequence: "2"
                enabled: root.qrPrompting
                onActivated: root.chooseQr(2)
            }

            Shortcut {
                sequence: "3"
                enabled: root.qrPrompting
                onActivated: root.chooseQr(3)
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

            // [ and ]: the Size pill's value, one pixel down or up
            Shortcut {
                sequence: "["
                enabled: root.editing && !root.picking && !root.editTyping && !root.editColourOpen
                onActivated: overlayEditLayer.stepSize(-1)
            }

            Shortcut {
                sequence: "]"
                enabled: root.editing && !root.picking && !root.editTyping && !root.editColourOpen
                onActivated: overlayEditLayer.stepSize(1)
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
                    root.saveScreenshot(0, 0, targetMon.width, targetMon.height, targetMon.name, "screen");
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
                sequence: "g"
                enabled: !root.capturing && !root.picking && !root.editing
                onActivated: root.toggleDetect()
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
                showGuides: !root.editing && !root.qrPrompting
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
                borderRadius: root.boxRadius(root.editArea ? root.editArea.kind : "region", shownRect.z, shownRect.w)
                outlineThickness: overlay.themeRef.outlineThickness
                onRegionSelected: (x, y, width, height) => {
                    root.saveScreenshot(x, y, width, height, overlay.modelData.name, "region");
                }
                onGlobalRegionSelected: (x, y, width, height) => {
                    root.saveScreenshot(x, y, width, height, "*", "region");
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
                borderRadius: root.boxRadius("window", selectionWidth, selectionHeight)
                outlineThickness: overlay.themeRef.outlineThickness
                animateSelection: overlay.themeRef.animations
                // Start on the window under the pointer, not at the last spot
                onVisibleChanged: {
                    if (visible)
                        snapTo(regionSelection.pointerX - overlay.modelData.x, regionSelection.pointerY - overlay.modelData.y);

                }
                onRegionSelected: (x, y, width, height) => {
                    root.saveScreenshot(x, y, width, height, overlay.modelData.name, "window");
                }
            }

            // Under the bar and its pills (z 1 and 2), which stay usable
            EditLayer {
                id: overlayEditLayer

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
                textSize: root.editStyle.textSize
                textFont: overlay.themeRef.editFont
                markerSize: root.editStyle.markerSize
                highlightHeight: root.editStyle.highlightSize
                smoothPasses: overlay.themeRef.editSmooth
                straighten: overlay.themeRef.editStraighten
                highlightOpacity: overlay.themeRef.editHighlightOpacity
                style: root.editStyle
                radius: overlay.themeRef.editRadius
                blurStrength: root.editStyle.blurSize
                swatches: overlay.themeRef.editPalette
                colourOpen: root.editColourOpen
                sizeOpen: root.editSizeOpen
                eraserSize: root.editStyle.eraserSize
                shiftX: root.editShift.x
                shiftY: root.editShift.y
                dragShift: root.editDrag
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
                onMoveShown: (shift) => root.editDrag = shift
                onErased: (i) => {
                    root.editOps = root.editOps.filter((_, k) => k !== i);
                    root.editSelected = -1;
                    root.editGroup = [];
                }
                onUndo: root.undoEdit()
                onRedo: root.redoEdit()
                onDone: root.finishEdit()
                onStyleEdited: (key, value, newStep) => root.setEditStyle(key, value, newStep)
                onColourToggled: (open) => {
                    root.editColourOpen = open;
                    if (open)
                        root.editSizeOpen = false;
                }
                onSizeToggled: (open) => {
                    root.editSizeOpen = open;
                    if (open)
                        root.editColourOpen = false;
                }
                onTypeAt: (index, x, y) => root.startTyping(index, x, y)
                onAreaMoved: (phase, gx, gy) => root.editMoveArea(phase, gx, gy)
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
                        root.saveScreenshot(0, 0, overlay.modelData.width, overlay.modelData.height, overlay.modelData.name, "screen");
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
                tipText: "Copy only: no file is saved. Click to turn off."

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
                    label: root.clipboardLabel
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

            QrPrompt {
                anchors.fill: parent
                z: 100
                visible: root.qrPrompting && overlay.isFocused
                theme: overlay.themeRef
                codes: root.qrCodes
                image: root.qrDir ? "file://" + root.qrDir + "/0.png" : ""
                clipboardLabel: root.clipboardLabel
                onChosen: (n) => root.chooseQr(n)
                onCancelled: root.cancelQr()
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

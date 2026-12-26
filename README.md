# qsshot

fork of [HyprQuickFrame](https://github.com/Ronin-CK/HyprQuickFrame)

a fully-featured Quickshell screenshot tool for Hyprland. you'll never need another screenshot tool.

![License](https://img.shields.io/badge/License-MIT-blue.svg)
![Wayland](https://img.shields.io/badge/Wayland-Native-green.svg)
![Quickshell](https://img.shields.io/badge/Built%20With-Quickshell-cba6f7.svg)
![Hyprland](https://img.shields.io/badge/Desktop-Hyprland-blue.svg)
![Nix](https://img.shields.io/badge/Nix-Flake-blue.svg)

## What this fork adds

- multi-monitor capture stitches all monitors into one image, or saves one image per monitor (`a` and `shift + a`). region drags can cross monitor edges.
- image search opens one or more engines (Google Lens, Yandex, Bing, TinEye, Lenso.ai, Baidu, Sogou, Shutterstock) in your browser with the screenshot on the clipboard. nothing uploads by itself; you paste it yourself.
- upload (off by default) puts the screenshot on a temporary public host and copies the link, so it embeds in Discord and other apps. Litterbox is the default host; links last 1, 12, 24 or 72 hours. any other host with an upload API works too, your own included. with Upload on, image search uses the link where the engine allows it, so there is nothing to paste.
- OCR copies the text from a screenshot. maths comes out as LaTeX and code as code blocks. it runs on a local model (Ollama, `deepseek-ocr:3b` by default) or any OpenAI-compatible server.
- translate opens the OCR text in Google Translate, Bing Translator or DeepL in your browser.
- upscale (off by default) makes small screenshots bigger and sharper with Upscayl's AI upscaler, before anything else uses them.
- rounded corners (off by default) cut the finished screenshot's corners round, up to a full circle or pill, or to match Hyprland's windows.
- edit, Temp, Share, Upload, Lens, OCR and Translate can all be on at once.
- QR codes in a region or window screenshot are read (on your computer), and you choose whether to copy the screenshot or the code's text.
- hover tips show a name and key after 1 second over icon buttons, then a description after 2 seconds.
- edit draws arrows and boxes on the picked area before it is captured, with undo and redo. satty or gradia still work instead.
- in region mode, panels, boxes and pictures under the pointer are outlined (found from the frozen screen's pixels, no AI). a click takes one, the mouse wheel steps out to what surrounds it, and drags snap to their edges.
- region and window capture and KDE Connect sharing from the original project still work.

## Shortcuts

- `r`: region mode
- `shift + r`: pick an aspect ratio for the region (16:9, 9:16, 1:1, ...), for this screenshot
- `w`: window mode
- `s`: full screen (one monitor)
- `a`: all monitors, combined into one image
- `shift + a`: all monitors, one image per monitor
- `e`: toggle Edit (while drawing: `v` select, `a` arrow, `r` box, `delete`, `ctrl + z` undo, `enter` capture; see [Edit](#edit))
- `t`: toggle Temp
- `k`: toggle KDE Share
- `u`: toggle Upload
- `l`: toggle image search (Lens)
- `shift + l`: pick the image search engines, for this screenshot
- `o`: toggle OCR
- `y`: toggle Translate (turns OCR on too)
- `f`: choose the file type for this screenshot
- `c`: copy the image, its file path, the upload link, or nothing, for this screenshot
- `m`: strip or keep the image's metadata, for this screenshot
- `n`: date or random file name, for this screenshot
- `x`: upscale off, auto (small images only) or always, for this screenshot
- `p`: hide or show the mouse cursor, for this screenshot
- `g`: turn area detection on or off, for this screenshot (see [Area detection](#area-detection))
- `1` / `2` / `3`: answer the QR code prompt (see [QR codes](#qr-codes))
- `esc` / `q`: quit (in the QR code prompt: go back)

Every option is also on the bar at the bottom. An active action shows as a coloured pill. Click the pill to turn it off.

In region mode, a drag can start on one monitor and end on another. Parts of the rectangle that no monitor covers come out empty.

## How a capture runs

Every capture goes through the same steps:

1. **Capture** into a private temp directory (`mktemp -d` under `$XDG_RUNTIME_DIR`, or `/tmp` if that is unset). It is deleted on exit. A region or window is checked for QR codes here, before anything else happens to it (see [QR codes](#qr-codes)).
2. **Upscale** (optional) with upscayl-bin, if the image is small or Upscale is set to always (see [Upscale](#upscale)). Every later step gets the bigger image.
3. **Edit** (optional): the shapes you drew on the area are drawn into the image (see [Edit](#edit)). With `annotationTool = "satty"` the image opens in satty instead: copy or press Enter to keep the result, or `ctrl + S` to save. Closing satty without either drops that image.
4. **Corners** (optional) are cut round (see [Rounded corners](#rounded-corners)). Everything after this gets the rounded image, except OCR, which reads the square one.
5. **Clipboard:** with OCR on and Clipboard on Text, this step is skipped and OCR copies its text later. Otherwise the image is copied in the chosen file type, together with a PNG and the file itself, so it pastes in any app (see [Pasting in any app](#pasting-in-any-app)). In path mode this step comes after Save, and the file's path is copied as text instead. With None it is skipped (see [Clipboard: image, path, text or none](#clipboard-image-path-text-or-none)). With Upload on it gets the link instead, after the upload.
6. **Save** to `~/Pictures/Screenshots` (see [Save folder](#save-folder)) in the chosen file type (JPG by default, see [File type](#file-type)), unless Temp is on. Before that the file is shrunk losslessly and its metadata stripped (see [Metadata and lossless shrinking](#metadata-and-lossless-shrinking)).
7. **Share** to your phone over KDE Connect. If no device answers, the notification says so.
8. **Upload** (optional) to a temporary host, and copy the link (see [Upload](#upload)).
9. **Lens** (image search) opens every chosen engine in your browser with the image on the clipboard. Press `ctrl + V` in each page (see [Image search](#image-search)).
10. **OCR** copies the text and shows a preview. It runs after Share and Lens, so they still get the image. The Clipboard pill starts on Text: pick Image, Path or Link instead and the text is only in the preview. If no text is found, the image is copied instead. If Lens is also on, the text replaces the image only after you have pasted once in each engine's page, or after 5 minutes.
11. **Translate** (optional) opens the text in a translation site in your browser (see [Translate](#translate)).
12. One notification lists what happened.

In region mode the box grows from where you press, and shows (with its size) once you move 5 pixels. A plain click does nothing by default. Set `[region] clickCapture = true` to make a click capture the whole monitor (see [Minimum size](#minimum-size)). Even then, with Share, Upload, Lens or OCR on, a click does nothing, so a stray click can't send the whole screen.

A dragged region smaller than `[region] minSize` (20 pixels) is dropped too (see [Minimum size](#minimum-size)).

`shift + a` captures all monitors at the same instant, then opens each one in satty in turn (with Edit on). Clipboard, Lens and OCR use the focused monitor's image. Share and Upload send every monitor's image.

gradia is used only for Edit on its own (or with `shift + a`). It starts detached, so the app can't wait for its result. If Temp, Share, Upload, Lens or OCR is also on, Edit uses satty.

### Edit

With Edit on, the area you pick stays on screen instead of being captured. This works for a region, a window, `s` (the monitor) and `a` (all monitors).

- Drag inside the area to draw. **Arrow** (`a`), **Line** (`l`), **Box** (`r` or `b`) and **Brush** (`d`, freehand) are on the toolbar under the area. Its size ("701 × 450") stays above the area while you draw.
- **Brush** smooths out hand jitter as you draw (`smooth = false` turns it off). Hold still for a moment at the end of a roughly straight stroke and it snaps to a straight line; keep moving to place its end, then let go. It becomes a Line, with end handles (`straighten = false` turns this off).
- **Text** (`t`): click inside the area and type. `enter` ends the text, `shift + enter` starts a new line, `esc` or a click elsewhere ends it too. Click a text with the Text tool to change it; delete all of it to remove it. **Fill** puts a translucent box behind it (dark behind light text, light behind dark).
- **Circle** (`c`): drag inside the area to draw an ellipse; hold `shift` while dragging for a circle. **Fill** fills it. Select picks an outline circle by its edge, a filled one anywhere inside, and resizes it by the handles of the box around it. The overlay's `c` (Clipboard) is off while editing.
- **Highlight** (`h`): drag to lay a translucent box over something. With the **Line** pill on, drag along a line of text instead: you get a band of fixed height on the line you pressed on, however the drag wanders up or down. Either way it is a box afterwards, which Select moves and resizes (grab it anywhere inside).
- **Eraser** (`e`): with **Stroke** on, hold the button and sweep over shapes; each one you touch is removed whole (a box by its outline, like Select; a filled, blurred or highlight box anywhere inside). With **Pixels** on it works like a real eraser: it rubs out the pixels of what you drew wherever you drag, and leaves the screenshot alone. Its tip is picked in a small tray that hangs under the Pixels pill: **Circle** or **Box**, each tile a preview that grows with the size. **Size** (or `[` and `]`) sets how big it is; an outline under the pointer shows it. Only shapes drawn before the rubbing are erased: draw over the spot again and the new shape stays. Moving a shape with Select doesn't move the rubbed-out part with it. One sweep is one undo step. The overlay's `e` (Edit) is off while editing; `esc` still leaves the editor.
- **Marker** (`m`): click inside the area to place a numbered circle. The first is 1, then 2, 3 and on (one more than the highest number there, so after an undo the number is reused). Hold the button and drag to place it exactly. The number is black or white, whichever stands out on the colour. Select moves it; Colour and Size are its pills. The overlay's `m` (Metadata) is off while editing.
- **Select** (`v`): drag a shape to move it, or drag one of its handles to resize it (an arrow's or a line's ends, a box's corners and sides, the corners and sides of the box around a brush stroke, which stretches the stroke). Hold `shift` while drawing an arrow or a line, or dragging one of its ends, to keep it level, upright or at 45°. Hold `shift` while dragging a corner handle to keep the shape's proportions. The picked shape gets a tinted outline with round handles, and a handle grows under the pointer. `delete` removes the picked shape. To pick several, drag a selection box from an empty spot (it picks every shape it touches) or `shift` + click (or `ctrl` + click) shapes to add or remove them; drag any of them to move them all, `delete` removes them all, and Colour recolours them all. `esc` drops the pick. A shape is picked by its line, so you can reach shapes inside a box. Shapes stay separate until the capture.
- Smaller pills under the toolbar change how the tool draws: **Colour**, **Round** (rounded corners, or round ends for a line or a brush stroke), and **Open** (the arrow head as two lines) for Arrow, or **Fill** and **Blur** for Box. Brush has Colour and Round (off: flat ends, and a held stroke that snaps straight gets flat ends too), Text has Colour and Fill. Select moves a text. A blur box blurs the screenshot under it instead of drawing lines, and covers shapes drawn before it. With Select, the pills show and change the picked shape.
- **Size** (the last pill) shows the size in pixels: the line width of an arrow, line, brush stroke, box or circle outline, the strength of a blur box, the font size of a text, the diameter of a marker, or the band height of a Line highlight. Click it for a slider with `-` and `+`, scroll on the pill, or press `[` and `]` (one pixel smaller or bigger). Each tool keeps its own size, so a thick brush leaves arrows as they were; a brush stroke that snaps straight keeps the brush's size. A filled box or circle has no Size. With Select it resizes the picked shape (a text keeps its top-left corner, a marker its centre).
- **Colour** opens a panel: the palette (the accent colour first), a colour square, hue and opacity sliders, and a hex code (`#rrggbb` or `#rrggbbaa`; `enter` applies it and closes the panel, `esc` closes it).
- `ctrl + z` undoes the last change (a new shape, a move, a resize, a delete, a style change), `ctrl + shift + z` (or `ctrl + y`) redoes it.
- `enter` (or **Done**) captures the area. Every other step then runs as usual.
- Hold `alt` and drag inside the area to move it, whatever the tool. The shapes stay where they are on the screen, so an arrow keeps pointing at the same thing; a shape that ends up outside the area is left out of the shot. The area can't leave the monitors.
- Drag outside the area to pick a new one (region mode). The drag has to go past `[region] minSize` both ways before the new box shows; a click or a small drag outside does nothing, and shrinking the box back below it before letting go keeps the old area. The shapes go with the old area.
- `esc` first lets go of the picked shape, then drops the area (a right click drops it too). One more `esc` quits.
- The bar stays up while you draw, so you can still change options (file type, clipboard, Upload, ...). Editor keys win over the overlay's keys while you draw: `a`, `r`, `d`, `l` and `t` pick editor tools, so click the bar for All, Region, Lens or Temp. Picking another mode on the bar (Window, ...) or turning Edit off drops the area. `s` starts again on the whole monitor.

The shapes are drawn into the image by the `qss-edit` helper after the capture and after Upscale, at the image's own size, so they stay sharp. How new shapes start out is in `[edit]`. What you pick with the pills lasts until the overlay closes and is never saved:

```toml
[edit]
color = "accent"      # the accent colour, or "#RRGGBB" / "#RRGGBBAA"
width = 4             # line width in pixels, at the screen's size (the Size pill changes it)
arrowWidth = 0        # line width for one tool; 0 = width (also lineWidth, boxWidth, circleWidth, brushWidth)
tool = "arrow"        # tool picked when the editor opens (select, arrow, line, box, circle, brush, text, highlight, marker, eraser)
round = true          # Round on for new shapes: true, false, or a list like ["arrow", "box"] (arrow, line, brush, box)
radius = 10           # corner radius of a rounded box, in pixels
arrowHead = "filled"  # or "open" (two lines)
box = "outline"       # or "fill", "blur"
blur = 8              # how strong a blur box is, in pixels
textSize = 20         # text size in pixels
textBackground = false  # start text with Fill on
markerSize = 28       # diameter of a numbered marker, in pixels
circle = "outline"    # or "fill"
eraser = "stroke"     # or "pixels": what the Eraser starts with
eraserShape = "circle"  # or "box": the Pixels eraser's tip
eraserSize = 20       # the Pixels eraser's size, in pixels
smooth = 2            # brush smoothing: false (off), or 1 to 10
straighten = true     # hold still at the end of a stroke to make it a straight line
highlight = "box"     # or "line": what the Highlight tool starts with
highlightHeight = 22  # height of a Line highlight, in pixels
highlightOpacity = 0.4  # 0.05 (faint) to 1 (solid)
font = "Atkinson Hyperlegible Next"  # any installed font (fontconfig name), drawn in bold
showBar = true        # keep the bottom bar up while editing (it still steps aside when the area covers it)
palette = ["#ff3b30", "#ffcc00", "#34c759", "#007aff", "#ffffff", "#000000"]
```

The bottom bar, its pills and action toggles hide while the area you drag (or are editing) covers them, and come back once it doesn't. With `showBar = false` they stay hidden the whole time you edit.

With `freeze = false` there is no still of the screen to blur, so a blur box shows as a frosted box until the capture.

`shift + a` (one image per monitor) still opens satty. Set `annotationTool = "satty"` (or `"gradia"`) to use them for everything, as before.

### Privacy

Nothing is uploaded unless Upload is on. Without it, image search uploads nothing itself: the image goes to a site only when you paste it in that site's page. Pasting is also the only way that works for Lens: it ties results to the browser session that uploaded the image, so a link from another uploader gives "Expired visual search".

With Upload on, the screenshot goes to the upload host (Litterbox by default) and anyone with the link can see it until it expires. The host also sees your IP address. Engines that search by link fetch the image from there. Turn Upload off for anything private.

OCR sends the screenshot only to the endpoint you set. The default is Ollama on `localhost`, so nothing leaves the machine. With Translate on, the text goes to the translation site in the page address, so it is also in your browser history.

Temp saves nothing to the save folder. Upload, Lens and OCR still work with Temp; the image stays in the temp directory until they finish.

## Requirements

1. [Quickshell](https://github.com/outfoxxed/quickshell) (or `noctalia-qs` on Fedora)
2. `grim`
3. `imagemagick`
4. `wl-clipboard`
5. `libnotify`
6. The `qss-edit` helper (for Edit; built with the others), or `satty` or `gradia` if you set `annotationTool` to them
7. `kdeconnect` (optional, for Share)
8. `xdg-utils` (optional, for Lens)
9. `oxipng` and `jpegtran` (from libjpeg-turbo) (optional, for smaller PNG and JPEG files)
10. The `qss-copy` helper (recommended, so JPG, WebP and other types paste in every app; without it the clipboard gets a PNG). Build it with `cargo build --release` in the repo (the Nix package ships it).
11. The `qss-upload` helper (optional, for Upload). Built with the others.
12. A vision model and the `qss-ocr` helper (optional, for OCR). Build the helper with `cargo build --release` in the repo (the Nix package ships it). For the default, install [Ollama](https://ollama.com) 0.13 or newer, then run `ollama pull deepseek-ocr:3b`.
13. `upscayl-bin` (optional, for Upscale): the `upscayl-ncnn` package (nixpkgs; the Nix package ships it), or the one inside the Upscayl app. Needs a Vulkan GPU driver.
14. The `qss-detect` helper (optional, for [Area detection](#area-detection)). Built with the others.
15. The `qss-qr` helper (optional, for [QR codes](#qr-codes)). Built with the others.

## Installation

### Arch Linux

```bash
sudo pacman -S grim imagemagick wl-clipboard libnotify satty oxipng libjpeg-turbo
```

### Fedora

```bash
sudo dnf install grim ImageMagick wl-clipboard libnotify satty oxipng libjpeg-turbo-utils
```

### Manual

```bash
git clone https://github.com/gravesxe/qsshot ~/.local/share/qsshot
mkdir -p ~/.local/bin
ln -s ~/.local/share/qsshot/bin/qsshot ~/.local/bin/qsshot
qsshot
```

For pasting in any file type, Upload, OCR and the Noctalia theme sync, build the Rust helpers once (needs `cargo`). The overlay finds `target/release/qss-copy`, `qss-upload` and `qss-ocr` on its own:

```bash
cd ~/.local/share/qsshot && cargo build --release
```

Make sure `~/.local/bin` is on your `PATH`. The launcher also finds the repo when it sits in `~/.config/quickshell/qsshot`.

### Nix

The repo has a `flake.nix`. It wraps Quickshell and all runtime tools.

Run it directly:

```bash
nix run github:gravesxe/qsshot
```

Or add it as a flake input:

```nix
inputs.qsshot.url = "github:gravesxe/qsshot";
```

Then add `inputs.qsshot.packages.${pkgs.system}.default` to your packages.

### Home Manager

The flake also ships a Home Manager module. It installs the package and writes `~/.config/qsshot/config.toml` from your Nix settings.

```nix
{
  imports = [ inputs.qsshot.homeManagerModules.default ];

  programs.qsshot = {
    enable = true;
    # Only the keys you want to change. Names match config.toml. Changing accent is the usual first step.
    settings = {
      accent = "#89b4fa";
      bar.text = "#80FFFFFF";
      ocr = {
        provider = "ollama";
        model = "qwen2.5vl:7b";
      };
      search.engines = [ "google" "yandex" "tineye" ];
      upload.expiry = "12h";
    };
  };
}
```

Leave `settings` empty and no config file is written, so the defaults apply. The file is a read-only symlink into the Nix store, so change settings in Nix rather than editing it.

A full theme example. Top-level keys come first; each `[section]` in `config.toml` becomes a nested attribute set. These are the defaults, shown so you can see the names. **Set only the colours you want to change.**

```nix
# DEFAULTS, for reference. Do not paste all of it: keep only what you change.
programs.qsshot.settings = {
  # Active tab
  accent = "#58a6ff";
  accentText = "#0d1117";

  # Look and feel
  dimOpacity = 0.6;
  borderRadius = 10;
  outlineThickness = 2;
  bottomMargin = 60;
  animations = true;
  annotationTool = "builtin";

  bar = {
    background = "rgba(13, 17, 23, 0.75)";
    border = "rgba(110, 118, 129, 0.35)";
    text = "#b1bac4";
    shadow = "#80000000";
  };

  toggle = {
    edit = "#79c0ff";
    temp = "#58a6ff";
    lens = "#E67E22";
    upload = "#3FB950";
    translate = "#F2CC60";
    ocr = "#9B59B6";
    shadow = "#80000000";
  };

  share = {
    connected = "#58a6ff";
    pending = "#8b949e";
    errorIcon = "#f0f6fc";
    errorBackground = "#ff7b72";
  };
};
```

Colours accept `#RRGGBB`, `#RRGGBBAA` (alpha last, as in CSS), `rgb(r, g, b)` and `rgba(r, g, b, a)`. Yes/no keys take `true` or `false`, or `1` or `0`.

The behaviour options, with every value the text options take. Each key is in `config.toml` with a comment, and these names match it:

> [!IMPORTANT]
> **Do not copy this whole block into your config.** It lists every option so you can see the values, not so you can set them all. Set only the options you want different from the defaults. Anything you leave out keeps its default from `config.toml`, also after an update. Options you copy unchanged freeze today's defaults, so a better default in a later version never reaches you. Your config then holds only your changes, so it stays short.

```nix
# EXAMPLE OF ALL OPTIONS AND VALUES. Do not paste all of it.
# Keep only the lines you want to change from the default.
programs.qsshot.settings = {
  freeze = true;                      # true or false
  cursor = false;                     # true or false
  annotationTool = "builtin";         # "builtin", "satty" or "gradia"

  # Hide overlay items you don't use. Region, Window, Edit and Temp stay.
  gui.hide = [ "share" "ocr" ];       # lens share upload ocr translate screen all
                                      # all-separate name type clipboard metadata
                                      # upscale cursor ratio

  ocr = {
    provider = "ollama";              # "ollama" or "openai"
    endpoint = "";                    # empty = the provider's default
    model = "deepseek-ocr:3b";        # any vision model
    prompt = "auto";                  # "auto" or your own one-line prompt
    apiKeyEnv = "";                   # NAME of an env var, openai only
    timeout = 120;                    # seconds
    tidy = true;
  };

  translate = {
    enabled = false;
    site = "google";                  # "google", "bing" or "deepl"
    language = "en";                  # "en" "es" "fr" "de" "ja" "zh-CN" (Google) / "zh-Hans" (Bing) ...
  };

  upload = {
    enabled = false;
    expiry = "24h";                   # "1h", "12h", "24h" or "72h"
    url = "";                         # empty = Litterbox
    fileField = "file";
    fields = [ "expires={hours}" ];   # placeholders: {expiry} {hours} {seconds} {env:NAME}
    headers = [ "Authorization: Bearer {env:MY_UPLOAD_TOKEN}" ];
    response = "";                    # empty = plain text, or a JSON path like "files.0.url"
    timeout = 120;
  };

  search.engines = [ "google" "yandex" "bing" "tineye" ];
                                      # also "lenso" "baidu" "sogou" "shutterstock", or [ "all" ]

  save = {
    dir = "";                         # empty = ~/Pictures/Screenshots
    format = "jpeg";                  # any type ImageMagick can write: "png" "webp" "avif" "jxl" ... or "ask"
    quality = 0;                      # 1-100, 0 = ImageMagick's default
    clipboard = "image";              # "image", "path" or "none"
    stripMetadata = true;
    randomName = false;
    optimise = true;
  };

  region = {
    ratio = "free";                   # "free" or "W:H", e.g. "16:9" "9:16" "1:1" "1.91:1"
    minSize = 20;                     # smallest drag in pixels, 0 = no limit
    clickCapture = false;             # true: a click captures the whole monitor
    sizeGradient = true;              # colour bands in the size label while you drag
    sizeGradientSpeed = 1;            # 2 = twice as fast, 0.5 = half
    sizeColor = "#ffffff";            # colour of the size numbers
  };

  corners = {
    radius = 0;                       # 0 = off, pixels, "50%" (of the short side) or "auto" (Hyprland's rounding)
    fill = "dynamic";                 # behind them in jpeg, bmp, ...: "dynamic" (black or white) or "#000000"
    appliesTo = [ "all" ];            # "region" "window" "screen" "all-monitors" "all-separate", or [ "all" ]
    matchSelection = true;            # false: the selection box always uses borderRadius
    selectionMin = "borderRadius";    # smallest box radius while it matches: "borderRadius" or pixels
    selectionMax = 0;                 # largest, 0 = no limit
  };

  qr.enabled = true;                  # ask what to copy when a region or window has a QR code

  upscale = {
    mode = "off";                     # "off", "auto" or "always"
    minEdge = 800;                    # auto: shorter side under this many pixels
    scale = 2;                        # 2, 3 or 4
    model = "";                       # e.g. "ultrasharp-4x"; empty = first one installed
    models = "";                      # empty = next to upscayl-bin
    bin = "";                         # empty = upscayl-bin on PATH
  };

  hooks.postSaveHook = "";            # %f path, %n name, %d folder, %t timestamp
};
```

Upscale model names: `realesrgan-x4plus` and `realesrgan-x4plus-anime` (upscayl-ncnn, which the Nix package ships), `upscayl-standard-4x`, `upscayl-lite-4x`, `high-fidelity-4x`, `ultrasharp-4x`, `remacri-4x`, `digital-art-4x` and `ultramix-balanced-4x` (Upscayl app).

## Command line

`qsshot` is the launcher. It works on any distro and hides the `quickshell` flags. Run `qsshot --help` for the full list.

```
Mode (pick one):
  -m, --mode MODE      region (default), window, screen, all, all-separate
  -r, --region   -w, --window   --screen   -A, --all   -S, --all-separate
  --ratio W:H          lock region drags to a ratio: 16:9, 9:16, 1:1, ... or free

Actions (combine freely):
  -a, --action LIST    comma, + or space separated: edit, temp, share, upload, lens, ocr, translate
  -e, --edit           draw on the area before capture (or open in satty/gradia)
  -t, --temp           clipboard only, save nothing
  -s, --share          send to your phone over KDE Connect
  -u, --upload         upload to a temporary public host and copy the link
  --expiry TIME        how long the link works: 1h, 12h, 24h or 72h
  -l, --lens           image search: open the engines, paste with ctrl + V
                       (with -u, engines that can search by link do so)
  --engines LIST       engines for -l: google, yandex, bing, tineye, lenso,
                       baidu, sogou, shutterstock or all (comma separated)
  -o, --ocr            copy the text instead of the image
  -y, --translate      after OCR, open the text in a translation site

Save:
  -f, --format FMT     file type for this run: jpeg, png, webp, avif, ... or ask
  -c, --clipboard WHAT copy the image (default), the file's path, or none
  --metadata WHAT      strip (default) or keep the image's metadata
  --dir PATH           save in this folder instead of ~/Pictures/Screenshots
  --name WHAT          date (default) or random file name
  --upscale WHEN       AI upscale: off, auto (small images only) or always
  --corners R          round the corners: pixels, 50%, auto (like Hyprland) or off
  --cursor WHAT        hide (default) or show the mouse cursor
  --detect on|off      outline found panels and pictures in region mode
  --bar WHERE          bar at the bottom (default), top, left or right
  --size-gradient on|off  colour bands in the region size label
  --size-gradient-speed N how fast the bands move (1 = default, 2 = twice as fast)

Other:
  --no-dmabuf          fix a blank overlay on Nvidia Vulkan
  --dry-run            print what would run, then exit
  -v, --version        show the version
  -h, --help           show the help
```

`screen`, `all` and `all-separate` capture straight away with no click. Options win over the `QSS_MODE` and `QSS_ACTION` environment variables.

```bash
qsshot                        # open the overlay
qsshot -w -t                  # window mode, clipboard only
qsshot --screen -t            # focused monitor to the clipboard, instantly
qsshot --all -e               # all monitors stitched, then edit
qsshot -t -o                  # region, copy the text, save nothing
qsshot -t -y                  # region, copy the text and open it translated
qsshot -m region -a edit,share
qsshot -f webp                # region, saved as WebP (this run only)
qsshot --screen -f ask        # focused monitor, pick the type first
qsshot -t -l --engines google,yandex,tineye   # region, search it on three engines
qsshot -t -u --expiry 1h      # region, upload, copy the link, save nothing
qsshot --ratio 9:16           # region locked to 9:16 (a phone story)
qsshot -t -o --upscale auto   # region, upscaled if small, copy the text
qsshot -w --corners auto      # window, corners cut like Hyprland's
qsshot --ratio 1:1 --corners 50% -f png   # a round screenshot
```

It finds Quickshell as `quickshell`, `qs` or `noctalia-qs`, and finds `shell.qml` next to itself, in `~/.config/quickshell/qsshot`, or in `/usr/share/qsshot`. Set `QSS_DIR` if yours lives elsewhere.

## Hyprland keybinds

Add these to `hyprland.lua` (as many as you want):

```lua
-- Open the overlay. Choose Edit, Save or Copy on the fly
hl.bind(mainMod .. " + SHIFT + S", hl.dsp.exec_cmd("qsshot"))
-- Window mode
hl.bind(mainMod .. " + SHIFT + W", hl.dsp.exec_cmd("qsshot -w"))
-- Window mode, clipboard only
hl.bind(mainMod .. " + ALT + W", hl.dsp.exec_cmd("qsshot -w -t"))
-- Region, clipboard only
hl.bind(mainMod .. " + SHIFT + C", hl.dsp.exec_cmd("qsshot -t"))
-- Region, edit in satty, copy, keep nothing on disk
hl.bind(mainMod .. " + SHIFT + E", hl.dsp.exec_cmd("qsshot -e -t"))
-- Instant: focused monitor, saved to ~/Pictures/Screenshots
hl.bind("Print", hl.dsp.exec_cmd("qsshot --screen"))
-- Instant: focused monitor, clipboard only
hl.bind("SHIFT + Print", hl.dsp.exec_cmd("qsshot --screen -t"))
-- Instant: all monitors stitched into one image
hl.bind(mainMod .. " + Print", hl.dsp.exec_cmd("qsshot --all"))
-- Instant: one image per monitor, each opened in the editor
hl.bind(mainMod .. " + SHIFT + Print", hl.dsp.exec_cmd("qsshot --all-separate -e"))
-- Region, then copy the text (OCR), nothing saved
hl.bind(mainMod .. " + SHIFT + T", hl.dsp.exec_cmd("qsshot -t -o"))
-- Region, then image search, nothing saved
hl.bind(mainMod .. " + SHIFT + L", hl.dsp.exec_cmd("qsshot -t -l"))
-- Region, then send to your phone over KDE Connect
hl.bind(mainMod .. " + SHIFT + P", hl.dsp.exec_cmd("qsshot -s"))
-- Region, edit, then save and send to your phone
hl.bind(mainMod .. " + CTRL + P", hl.dsp.exec_cmd("qsshot -e -s"))
-- Everything on: edit, copy, send, Lens and OCR
hl.bind(mainMod .. " + CTRL + A", hl.dsp.exec_cmd("qsshot -e -t -s -l -o"))
```

Or in `hyprland.conf`:

```ini
bind = SUPER SHIFT, S, exec, qsshot
bind = SUPER SHIFT, W, exec, qsshot -w
bind = SUPER ALT, W, exec, qsshot -w -t
bind = SUPER SHIFT, C, exec, qsshot -t
bind = SUPER SHIFT, E, exec, qsshot -e -t
bind = , Print, exec, qsshot --screen
bind = SHIFT, Print, exec, qsshot --screen -t
bind = SUPER, Print, exec, qsshot --all
bind = SUPER SHIFT, Print, exec, qsshot --all-separate -e
bind = SUPER SHIFT, T, exec, qsshot -t -o
bind = SUPER SHIFT, L, exec, qsshot -t -l
bind = SUPER SHIFT, P, exec, qsshot -s
bind = SUPER CTRL, P, exec, qsshot -e -s
bind = SUPER CTRL, A, exec, qsshot -e -t -s -l -o
```

The launcher is just a wrapper. These env vars do the same thing and still work: `QSS_MODE` (`region`, `window`, `screen`, `allCombined`, `allSeparate`) and `QSS_ACTION` (any mix of `edit`, `temp`, `share`, `lens`, `ocr`).

## Configuration

Copy the default `config.toml` to `~/.config/qsshot/config.toml` to change it. Changes apply straight away. All user config lives in `~/.config/qsshot/` (or `$XDG_CONFIG_HOME/qsshot/`).

The shipped `config.toml` holds every default. Your file only needs the keys you want to change; anything you leave out keeps its default.

1. Defaults: `config.toml` in the install directory
2. Overrides: `~/.config/qsshot/config.toml`

```toml
# Turn animations on or off
animations = true
# Edit tool for the Edit action: "builtin" (draw on the area), "satty" or "gradia"
annotationTool = "builtin"
# Freeze the screens while you pick (true), or keep them live (false)
freeze = true
# Show the mouse cursor in screenshots (true), or hide it (false)
cursor = false
```

### Hiding buttons

Remove what you don't use from the overlay, for example Share if you don't use KDE Connect:

```toml
[gui]
hide = ["share", "ocr"]
```

| id             | Removes                                       |
| -------------- | --------------------------------------------- |
| `lens`         | the Lens tab, its Search pill and `shift + L` |
| `share`        | the Share tab                                 |
| `upload`       | the Upload tab, its Keep pill and `u`         |
| `ocr`          | the Text (OCR) tab                            |
| `translate`    | the Translate tab and `y`                     |
| `screen`       | the This screen button                        |
| `all`          | the All monitors, combined button             |
| `all-separate` | the All monitors, separate button             |
| `name`         | the Name pill                                 |
| `type`         | the Type pill                                 |
| `clipboard`    | the Clipboard pill                            |
| `metadata`     | the Metadata pill                             |
| `upscale`      | the Upscale pill and `x`                      |
| `cursor`       | the Cursor pill and `p`                       |
| `ratio`        | the Ratio pill and `shift + R`                |

A hidden item's key goes too (`k` for Share, and so on). Region, Window, Edit and Temp can't be hidden. Command-line flags still work: `qsshot --share` shares even with Share hidden, and its pill shows next to the bar so you can still turn it off. A hidden pill's setting keeps its `config.toml` value, so `hide = ["metadata"]` with `stripMetadata = true` always strips.

With Home Manager: `programs.qsshot.settings.gui.hide = [ "share" "ocr" ];`

### Bar position

The bar sits at the bottom of the screen by default. Move it to another edge:

```toml
[gui]
barPosition = "left"   # "bottom", "top", "left" or "right"
```

On the left or right it stands upright, one tab per row. The pills go on the side facing the middle of the screen, the action toggles above and below it, and hover tips open towards the middle. `bottomMargin` is the distance from whichever edge it is on. `--bar top` (or `QSS_BAR=top`) sets it for one run.

### Freeze

By default the overlay shows a still of each monitor, so a video, a game or a menu stays exactly as it was when you pressed the key while you choose the area.

The `qsshot` command grabs the monitors first, before it starts the overlay, so the still is the screen about 25 ms after the key press. The overlay takes longer to show up (see Cursor below), and a still grabbed by it would miss whatever changed meanwhile. Starting the overlay some other way (`quickshell -p ...`) skips this, and the still is grabbed once the overlay has started. With `freeze = false` the screens stay live under the dim and the capture is whatever is on screen when you click. Use it if you want to pick an area while something keeps moving, then catch it at the right moment. This is a config setting only: there is no button or flag for it. It applies straight away, like the rest of `config.toml`.

### Cursor

Screenshots leave the mouse cursor out by default. Show keeps it: the cursor as it was when you started qsshot, with its real shape (arrow, hand, text bar) and in its real spot. The crosshair you drag with never ends up in the shot. The **Cursor** pill above the bar (or `p`) switches between Hide and Show for this screenshot only, and the overlay shows you which one you get. `cursor = true` in `config.toml` makes Show the default; `--cursor show` (or `QSS_CURSOR=show`) sets it for one run.

How it works: Hyprland can draw the cursor into every capture, even when grim asks it not to (seen on Hyprland 0.57 with NVIDIA). So qsshot grabs each monitor twice before the overlay appears: once as is, at the key press (see Freeze), and once with Hyprland's `cursor:invisible` turned on. The screenshot is cut from these grabs, the same ones the overlay shows, so the live cursor never matters and nothing blinks when you capture. Show uses the first grab. Hide uses it too, with the cursor covered by a small piece of the clean grab, when the only things that changed under the cursor lie inside that piece (the cursor itself, a small hover effect). Switching Hide and Show then changes nothing else. Over something moving (a video under the cursor), Hide still uses the first grab and covers just the cursor (about 1.5 times its size) with the same spot of the clean grab, which comes about a second later, so that small square of the video can be from a slightly later frame. When still content changed past that piece (a row that was highlighted while the cursor was on it), Hide uses the whole clean grab instead, 0.6 to 1 second after the key press.

The cursor blinks once, when qsshot opens, until Hyprland has really dropped it from captures: 0.2 to 0.5 seconds when the mouse and the screen around it are still, about 1.1 seconds when either moves (qsshot can't tell the cursor leaving from the picture changing, so it waits). The hypr-dynamic-cursors plugin makes it slower. This happens while Quickshell starts, so the overlay appears after about 0.65 to 0.9 seconds, or about 1.6 seconds with something moving under the cursor (measured on a 14900K with an RTX 5070). If the cursor is already invisible, qsshot leaves it alone. If qsshot is killed while the cursor is hidden, the cursor comes back by itself after 4 seconds.

On a scaled monitor, without ImageMagick, or if the grabs fail, qsshot captures the screen live as before, hiding the cursor for a moment (a second blink).

A cursor that a game draws itself (Roblox, for example) is part of the window and always stays. With `freeze = false` there is no still: Show then keeps the live cursor (the crosshair, in region mode) and Hide removes it, with a blink when you capture.

### Aspect ratio

```toml
[region]
# "free", or "W:H" such as "16:9", "9:16", "1:1"
ratio = "free"
```

In region mode a **Ratio** pill shows above the bar. Click it (or press `shift + R`) to pick Free, 1:1, 4:3, 3:2, 16:9, 21:9, 3:4, 2:3, 9:16 or 4:5 for this screenshot. Picking one switches to region mode. `--ratio 9:16` (or `QSS_RATIO=9:16`) sets the starting value for one run. Any `W:H` works in `config.toml` and `--ratio`, such as `1.91:1`.

With a ratio on, the box is the biggest one of that ratio inside what you drag, anchored where you pressed. With `clickCapture` on, a click without a drag takes the biggest box of that ratio, centred on the monitor. Whole-number ratios grow in whole steps (16:9 in steps of 16×9 pixels), so the file is exactly that ratio at scale 1 and 2. At a fractional scale it can be off by a pixel.

### Area detection

```toml
[region]
# Outline panels, boxes and pictures under the pointer. Default true.
detect = true
# Drags snap to their edges (hold Ctrl to drag freely). Default true.
snap = true
```

In region mode, the panel, box or picture under the pointer is outlined before you press anything. Click to take it, like a finished drag. Scroll up to step out to whatever surrounds it (a cover, then its panel, then the window), scroll down to step back in. While you drag, the corners snap to the edges of what was found when they come within 8 pixels; hold Ctrl to drag freely. `g` (or `--detect on|off`, `QSS_DETECT`) turns it on or off for one screenshot.

`qss-detect` finds them in the frozen still of each monitor, in the background (about 50 to 90 ms a 1080p monitor), so the overlay never waits. It uses plain pixel checks, no AI:

- boxes: long straight edges forming a rectangle, rounded corners and pills included. Panels split by dividers give each pane and the whole. The screen's edge counts as a side when something is cut off by it.
- pictures: areas full of small colour changes (photos, covers, video, thumbnails), cut apart at plain gaps and trimmed to what is drawn. A picture with its own frame is taken whole, not the card or hover frame round it. A box the same size as the pictures next to it in a row or column (a dark thumbnail, one made of plain shapes) is a picture too. In a row or grid of same-size pictures, a spot that holds something counts as one even with weak edges (a dark photo on a dark page, a flat drawing, a thumbnail under a tooltip). A plain sky or dark corner inside a picture's border stays part of it. A blurred, grainy background behind a see-through window counts as plain.
- video: the launcher takes two stills about a second apart. Whatever moved between them is a picture, even a dark one with no detail.
- windows: every Hyprland window on show, from `hyprctl`, unless its border was found already.

What is drawn inside a picture is not an area of its own. Small things are left out on purpose: a picture needs 48 pixels each way, a box 28, so fewer stray outlines show up.

It only sees what is drawn. Panes with the same background and no line between them (common in VS Code themes) are not found. It needs the freeze stills, so it is off with `freeze = false`, and it is off while an aspect ratio is set.

### Minimum size

```toml
[region]
# Smallest dragged region in pixels, width and height. 0 = no limit.
minSize = 20
# true: a click without a drag captures the whole monitor. Default false.
clickCapture = false
```

A drag smaller than this in either direction captures nothing and clears the selection, so a shaky click can't make a tiny screenshot. A click with almost no movement does nothing, unless `clickCapture = true`: then it takes the whole monitor (still nothing if Share, Upload, Lens or OCR is on). These are config settings only: there is no button or flag.

### Size label

```toml
[region]
# true: sizeColor and accent colour bands slide through the size numbers
sizeGradient = true
# How fast the bands move: 1 = one band every 2.4 s, 2 = twice as fast
sizeGradientSpeed = 1
# Colour of the numbers
sizeColor = "#ffffff"
```

While you drag, the region's size (`1153 × 576`) shows above it. It appears once the box is at least `minSize` wide and tall, the smallest region that can be captured. By default bands of `sizeColor` (white) and the accent colour slide through the numbers. Set `sizeGradient = false` for plain numbers in `sizeColor`. `--size-gradient off` (or `QSS_SIZE_GRADIENT=off`) turns the bands off for one run, `on` turns them on. `--size-gradient-speed 2` (or `QSS_SIZE_GRADIENT_SPEED=2`) sets the speed for one run.

### File type

Every run starts with the type set in `config.toml` (JPG if you don't set one):

```toml
[save]
# Any type your ImageMagick can write, or "ask" to pick before each capture
format = "jpeg"
# Quality for lossy types (jpeg, webp, avif, jxl, heic), 1-100. 0 = ImageMagick's default
quality = 0
```

The **Type** button above the bar (or `f`) shows the current type and opens a picker with the 20 most common types. Types your ImageMagick can't write are greyed out. Use the arrow keys and `Enter`, or click; `Esc` or right-click closes it. The pick applies to this screenshot only. The next one starts from the `config.toml` default again, so the config stays the one place that sets it (Home Manager included).

`--format` (or `QSS_FORMAT`) sets the starting type for one run, for example in a keybind.

The type applies to the saved file and to the clipboard, so Temp copies in it too (see [Pasting in any app](#pasting-in-any-app)). Screenshots are captured as PNG and converted with ImageMagick, which can write `jpeg`, `png`, `webp`, `avif`, `jxl`, `heic`, `qoi`, `tiff`, `bmp`, `exr` and many more. Run `magick -list format` to see yours; a `w` in the Mode column means it can write that type.

Image search and OCR always use PNG. If a type can't be written (a missing codec, or an image too large for ICO), PNG is used and the notification says so.

### Pasting in any app

An app asks the clipboard for the types it knows, and most only know PNG. Chromium and every Electron app (Discord included) paste nothing at all when the clipboard holds only a JPG or WebP, and many GTK and Qt apps are the same. So the clipboard offers the screenshot three ways at once, and each app takes the one it understands:

- the image in the chosen type (`image/jpeg`, `image/webp`, ...), for apps that read it;
- a PNG of the same image, for apps that only paste PNG (image editors, office apps);
- the file itself (`text/uri-list`), so apps that take files attach the real file in the chosen type, with its name. Discord, browsers and file managers do this: pasting a JPG screenshot into Discord uploads `Screenshot_....jpg`, not a PNG.

The file is a copy kept in `$TMPDIR/qsshot-<uid>/` (`/tmp/...` by default), private to you, since the temp directory is gone once the capture ends. Copies older than a day are removed. Text boxes don't get a `file://` path: only the image and file types are offered.

This needs the `qss-copy` helper (see [Requirements](#requirements)), because `wl-copy` offers only one type. Without it the clipboard gets just the PNG. Image search always pastes a PNG; browsers turn any pasted image into PNG anyway.

### Clipboard: image, path, text or none

```toml
[save]
# "image" (the picture), "path" (the file's full path, as text) or "none" (save only)
clipboard = "image"
```

The **Clipboard** button next to Type (or `c`) cycles Image → Path → None for this screenshot only. `--clipboard path` (or `QSS_CLIPBOARD=path`) sets the starting value for one run.

None copies nothing and only saves. It can't be picked while Temp or Lens is on: with Temp nothing would be kept at all, and image search needs the image on the clipboard to paste. Turning Temp or Lens on while None is set switches it to Image, and it stays Image if you turn them off again. With OCR on, None copies nothing at all; the text is only in the preview.

In path mode the clipboard gets the saved file's path. With several monitors (`shift + a`) it gets every path, one per line. With Temp nothing goes to the save folder, so the file is kept in `$TMPDIR/qsshot-<uid>/` (`/tmp/...` by default) and that path is copied. The folder is private to you; files in it are removed after a day, and the system clears it like the rest of `/tmp`.

- With Lens, the image is on the clipboard for one paste in each engine's page, then the path comes back (or after 5 minutes).
- With Share, the phone gets the file but not the clipboard, since a local path is no use there.

With Upload on, the cycle gains **Link**, and Upload starts on it (see [Upload](#upload)). None is still allowed with Upload, unless Temp or Lens is on.

With OCR on, the cycle gains **Text**, and OCR starts on it: the text goes on the clipboard and the image is not copied. Pick Image, Path or Link to keep that on the clipboard instead; the text is then only in the preview. If OCR finds no text, Text copies the image. Turning OCR off drops Text. With both Upload and OCR on from the start, it starts on Text. Text and Link can't be set in `config.toml` or `--clipboard`: they come with their action.

Translate with DeepL, or with text too long for the page address, needs the text on the clipboard to paste. It copies the text then, whatever the pill says.

### Save folder

```toml
[save]
# Empty: ~/Pictures/Screenshots
dir = "~/Pictures/Shots"
```

Screenshots are saved in `$XDG_PICTURES_DIR/Screenshots`, or `~/Pictures/Screenshots` if that is unset. `dir` picks another folder: an absolute path or `~/...` (anything else is taken from your home folder). It is made if it does not exist. `--dir PATH` (or `QSS_SAVE_DIR`) picks the folder for one run; a relative `--dir` is taken from the folder you run the command in. There is no button.

```bash
qsshot --dir ~/Pictures/Bugs
```

### Random file names

```toml
[save]
# Random file names instead of screenshot-<date>_<time>
randomName = false
```

Screenshots are named `screenshot-<date>_<time>` by default (with the monitor name added for `shift + a`). With `randomName` on they get 5 to 10 random letters and digits instead, such as `k3v9x0q.jpg`, so the name says nothing about when you took it. This applies to the saved file, the file on the clipboard (what Discord or a browser shows when you paste it) and a copied path, Temp included. With `shift + a` each monitor gets its own name.

The **Name** button, first in the row above the bar (or `n`), switches between Date and Random for this screenshot only. `--name random` (or `QSS_NAME=random`) sets the starting value for one run. The post-save hook's `%t` placeholder is still the date and time.

### Metadata and lossless shrinking

```toml
[save]
# Remove hidden data (EXIF, XMP, comments, dates) from saved, copied, shared and searched images
stripMetadata = true
# Make files smaller without changing a single pixel
optimise = true
```

**Metadata.** A plain grim capture has none, but ImageMagick writes the capture date and time into PNGs, and an editor may add its own tags. With `stripMetadata` on, everything that leaves the app has them removed: the saved file, the clipboard, KDE Connect, the upload and the image you paste into image search. The **Metadata** button next to Clipboard (or `m`) switches between Strip and Keep for this screenshot only. `--metadata keep` (or `QSS_METADATA=keep`) sets the starting value for one run.

**Lossless shrinking.** With `optimise` on, each file is re-encoded in a few lossless ways, and the smallest one is kept, but only if it is smaller than the normal file _and_ ImageMagick confirms every pixel is identical. If neither holds, the normal file is kept as it is, so a file never gets bigger or changes how it looks. What it tries:

- PNG: `oxipng` if installed (usually 5 to 20% smaller), otherwise ImageMagick at maximum compression
- TIFF: Zip and LZW compression (the default is none; often 70% smaller)
- JPEG: `jpegtran -optimize -progressive` if installed (a few % smaller; it rewrites the coding, not the image)
- WebP, AVIF, HEIC and JXL are lossy by default, so there is nothing lossless to gain; QOI, BMP and others have no options. These are left alone.

This keeps the smallest of the encodings tried. It can't prove no smaller file exists; finding the smallest possible PNG is not practical. Shrinking runs after the clipboard copy, so the clipboard doesn't wait. A large PNG takes a few seconds, while the overlay is already gone. With Temp and only the image copied, nothing is kept, so it is skipped. The notification shows how much was saved.

### Rounded corners

```toml
[corners]
# 0 = off, a radius in pixels, "50%" of the short side, or "auto"
radius = 0
# Behind the corners in types without transparency: "dynamic" or a colour
fill = "dynamic"
# "region", "window", "screen", "all-monitors", "all-separate", or "all"
appliesTo = ["all"]
# The selection box shows the screenshot's corners. false: always borderRadius
matchSelection = true
# Limits for the box while it matches, in pixels: "borderRadius" or a number
selectionMin = "borderRadius"
# 0 = no limit
selectionMax = 0
```

Cuts the corners of the finished screenshot round. `radius` is in pixels at the screen's size, so an upscaled image keeps the same look. It never goes past half the shorter side: there a square becomes a circle and anything else a pill. `"50%"` always gives that. `"auto"` uses Hyprland's own rounding (`decoration:rounding`), so a window comes out without bits of wallpaper in its corners. It reads the global value, not window rules.

The cut-off part is transparent. JPG, BMP and other types that can't do that (or do it badly) get `fill` behind the corners instead. `"dynamic"` picks black or white, whichever stands out more from the image near its corners. The file type never changes because of this. With JPG, the clipboard's PNG still has transparent corners, but apps that paste the file (Discord) show the fill.

The selection box shows the same corners while you pick, but never less than `selectionMin` or more than `selectionMax`. These limits only change the box, not the screenshot. `selectionMin` starts at `borderRadius` (10), so the box stays rounded when the screenshot is square. Set `selectionMin = 0` to see the exact corners, square ones included. Set `matchSelection = false` to give the box and the screenshot separate corners: the box then always uses `borderRadius`, and doesn't show what a big `radius` cuts off. OCR reads the image before the cut, so no text is lost.

`--corners 24` (or `QSS_CORNERS=24`) sets the radius for one run. It then applies whatever `appliesTo` says; `--corners off` turns it off. There is no button.

### QR codes

```toml
[qr]
# Look for QR codes in region and window screenshots. Default true.
enabled = true
```

If a region or window screenshot has a QR code in it, a prompt shows the code and its text before anything is saved, copied or uploaded. It asks what should go on the clipboard:

- `1`: what the Clipboard button says (Image, Path, None, ...), as if there was no code
- `2`: the code's link or text
- `esc`, `q` or right-click: go back to picking, with your options as they were. This screenshot is dropped. With Edit on, you go back to your drawing.

The answer only changes the clipboard. Saving, Upload, Share and the rest go on as usual.

With several codes, `2` copies every text in one go, one per line, and `3` copies each one on its own, so a clipboard history gets them all. The first code is copied last, so that is the one that pastes. The same text twice counts as one code.

A text over 300 characters is not shown, but still copied in full. For a link, the prompt then shows the site it goes to. Codes are read by `qss-qr` on your computer, and links are never opened.

Full screen and all-monitor screenshots are not checked. There is no button for this, only the config key.

### Upscale

```toml
[upscale]
# "off", "auto" (only when the short side is under minEdge pixels) or "always"
mode = "off"
minEdge = 800
# 2, 3 or 4
scale = 2
# Empty: realesrgan-x4plus or upscayl-standard-4x, whichever is installed
model = ""
# Empty: next to upscayl-bin
models = ""
# Empty: upscayl-bin on PATH
bin = ""
```

Upscale makes a screenshot bigger and sharper with [Upscayl](https://upscayl.org)'s command-line tool, `upscayl-bin` (Real-ESRGAN). It runs right after the capture, so editing, the clipboard, the saved file, upload, image search and OCR all get the bigger image. Annotations you draw are not upscaled.

With `auto`, only small images are upscaled: those whose shorter side (width or height) is under `minEdge` pixels. A small region of text gets bigger; a full-screen capture is left as it is. With `always`, every screenshot is upscaled, which takes a few seconds on a big one. The notification says when an image was upscaled, or why it wasn't.

Install `upscayl-ncnn` (it brings the Real-ESRGAN models), or point `bin` at the `upscayl-bin` inside the Upscayl app (in its `resources/bin` folder); its models are found next to it. The Upscayl app's models (`ultrasharp-4x`, `high-fidelity-4x`, `digital-art-4x`, ...) can be used with `model`; set `models` to their folder if upscayl-bin is from `upscayl-ncnn`. On NixOS the Upscayl app's own `upscayl-bin` only runs inside the app, so use `upscayl-ncnn`.

The model guesses detail that isn't in the image. Text usually comes out cleaner, but a letter can come out changed, so check anything that matters. If upscayl-bin is missing or fails, the screenshot carries on at its normal size.

The **Upscale** pill above the bar (or `x`) cycles Off → Auto → On for this screenshot only. `--upscale auto` (or `QSS_UPSCALE=auto`) sets the starting value for one run.

### Upload

Upload is off by default. Turn it on for one screenshot with the **Upload** tab (or `u`), or for every screenshot in `config.toml`:

```toml
[upload]
# true = Upload is on for every screenshot (the Upload tab turns it off for one)
enabled = false
# How long the link works: "1h", "12h", "24h" or "72h"
expiry = "24h"
```

The screenshot is uploaded in the chosen file type, with its file name, and the link goes on the clipboard. Paste it in Discord or any chat and it shows as an embed. The notification shows the link and when it expires.

While Upload is on, a **Keep** pill joins the row above the bar. Click it to cycle 1h → 12h → 24h → 72h for this screenshot. `--expiry 1h` (or `QSS_EXPIRY=1h`) sets the starting value for one run.

- The Clipboard pill starts on **Link**. You can still switch it to Image or Path; the link is then only in the notification.
- With Temp, nothing is saved, but the upload still happens.
- With several monitors (`shift + a`), every image is uploaded and the links are copied one per line.
- With OCR on too, the pill starts on Text. Switch it to Link to copy the link.
- If the upload fails, the image is copied instead and the notification says why.

Anyone with the link can see the image until it expires (see [Privacy](#privacy)).

#### Other hosts

By default the screenshot goes to [Litterbox](https://litterbox.catbox.moe): free, no account, files up to 1 GB, deleted after the expiry. Any host that takes a `multipart/form-data` upload works instead: Catbox, a 0x0-style host, Zipline, XBackBone, Chibisafe or your own server.

```toml
[upload]
# Empty = Litterbox, and the keys below are not used
url = "https://example.com/api/upload"
# Form field that carries the file
fileField = "file"
# Extra form fields, "name=value"
fields = ["expires={hours}"]
# Extra headers, "Name: value"
headers = ["Authorization: Bearer {env:MY_UPLOAD_TOKEN}"]
# Where the link is in the reply: empty = the reply is the link as plain text,
# otherwise a JSON path such as "data.link" or "files.0.url"
response = "files.0.url"
# Seconds before giving up
timeout = 120
```

Fields and headers can use `{expiry}` (`24h`), `{hours}` (`24`), `{seconds}` (`86400`) and `{env:NAME}` (an environment variable). Keep tokens in an environment variable rather than in `config.toml`, which is a world-readable file in the Nix store with Home Manager. Not every host deletes files after the expiry: that depends on the host, not on this setting.

The upload uses `http_proxy`, `https_proxy` and `no_proxy` like OCR does. It needs the `qss-upload` helper (see [Requirements](#requirements)).

### Image search

The Lens action (`l`) opens image search engines in your browser and puts the screenshot on the clipboard. Press `ctrl + V` in each page to search it. The engines to open are set in `config.toml`, as a list:

```toml
[search]
# Any of: "google", "yandex", "bing", "tineye", "lenso", "baidu", "sogou", "shutterstock", or "all"
engines = ["google"]
```

| Engine             | id             | In the page                              | With Upload on   |
| ------------------ | -------------- | ---------------------------------------- | ---------------- |
| Google Lens        | `google`       | `ctrl + V`                               | searches by link |
| Yandex Images      | `yandex`       | `ctrl + V`                               | searches by link |
| Bing Visual Search | `bing`         | `ctrl + V`                               | searches by link |
| TinEye             | `tineye`       | `ctrl + V`                               | searches by link |
| Lenso.ai           | `lenso`        | `ctrl + V`                               | `ctrl + V`       |
| Baidu              | `baidu`        | `ctrl + V`                               | `ctrl + V`       |
| Sogou              | `sogou`        | click the camera icon, then `ctrl + V`   | searches by link |
| Shutterstock       | `shutterstock` | click "Search by image", then `ctrl + V` | same as without  |

With Lens on, a **Search** button joins the pills above the bar and shows the engines (`Google Lens`, `Yandex +2`, `All`). Click it (or press `shift + L`) to open a list where you can tick any number of engines, or All. Arrow keys or `Tab` move, `Space` ticks, `Enter` confirms (and turns Lens on, if `shift + L` opened the list), `Esc` or right-click closes. The choice applies to this screenshot only; the next one starts from `config.toml` again. `--engines google,yandex` (or `QSS_ENGINES`) sets the starting list for one run.

The image stays on the clipboard until you copy something else, so you can paste it in every page, and again later. Two cases need the clipboard back afterwards:

- With Clipboard on Text (OCR), the text replaces the image once you have pasted once in each page.
- With Clipboard set to Path, the path comes back the same way.

If you don't paste in every page, they take over after 5 minutes. Clipboard None isn't available with Lens, since there would be nothing to paste.

With Upload on, engines that can search by link get the uploaded link in the page address, and the results load with nothing to paste. The picker marks them "by link, no paste". The rest still need `ctrl + V`: the image is offered for one paste in each of their pages, then the link comes back. If the upload fails, every engine falls back to pasting.

Every engine opens its own tab. Without Upload, each one sees the image only when you paste it there (see [Privacy](#privacy)).

### OCR

```toml
[ocr]
# "ollama", or "openai" for any OpenAI-compatible server (llama.cpp, LM Studio, vLLM, OpenRouter...)
provider = "ollama"
# Empty = http://localhost:11434 (ollama) or http://localhost:8080/v1 (openai)
endpoint = ""
model = "deepseek-ocr:3b"
# "auto" picks a prompt that suits the model
prompt = "auto"
# openai only: NAME of the env var that holds the API key
apiKeyEnv = ""
timeout = 120
# Drop heading marks and extra spaces from the text
tidy = true
```

Models:

`deepseek-ocr:3b` is the default. It is small, fast and good at LaTeX. It only follows its own fixed prompts, so code comes out as plain lines, and it sometimes adds headings that aren't there.

If the GPU is too full for Ollama to read the image, OCR tries once more with the model in system RAM. That is slower (about 20 seconds with `deepseek-ocr:3b` on an RTX 5070 PC).

A general vision model such as `qwen2.5vl` or `gemma3` works too. With `prompt = "auto"` it asks for plain text only, code in fenced blocks, maths as LaTeX and tables as Markdown. It is slower and heavier, but the formatting is better.

Output is cleaned on every model. Maths becomes `$...$` / `$$...$$`, an outer code fence is stripped, and runaway repeated lines are cut.

With `tidy` on (the default) the text is also tidied, line by line:

- Markdown heading marks go: `## Note` becomes `Note` (`Note` with an `===` underline too). The prompt for general models also asks for no headings.
- Runs of spaces inside a line become one space, and spaces at the start and end of lines go. Tabs and odd spaces (no-break, thin, ...) count as spaces.
- Indentation that is part of the layout stays: list items keep their nesting, and only the indent every line of a paragraph shares is removed.
- Code blocks (` ``` ` or `~~~` fences) and `` `inline code` `` keep their spacing; only spaces at line ends are removed there.

Set `tidy = false` to get the model's text as it is. To test a model without opening the overlay:

```bash
QSS_OCR_MODEL=qwen2.5vl:7b target/release/qss-ocr some-image.png   # or qss-ocr from the Nix package
```

### Translate

Translate (`y`) opens the OCR text in a translation site in your browser, translated into your language. It needs the text, so it turns OCR on; turning OCR off turns it off.

```toml
[translate]
# true = Translate is on for every screenshot (the Translate tab turns it off for one)
enabled = false
# "google" (Google Translate), "bing" (Bing Translator) or "deepl"
site = "google"
# Language to translate into, as a code: "en", "es", "fr", "de", "ja", ...
language = "en"
```

The source language is detected by the site. The text is still copied as usual.

| Site             | id       | What happens                                                                                                                                                      |
| ---------------- | -------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Google Translate | `google` | opens with the text filled in and translated                                                                                                                      |
| Bing Translator  | `bing`   | opens with the text filled in and translated                                                                                                                      |
| DeepL            | `deepl`  | opens empty: press `ctrl + V`. DeepL ignores text in the address unless the source language is given, and it uses the target language you last picked on the site |

Text too long for a page address (a few thousand letters, fewer in scripts such as Chinese or Arabic) opens the page empty too, ready to paste, and the notification says so. Language codes differ a little between sites for some languages: Chinese is `zh-CN` on Google and `zh-Hans` on Bing.

Site and language are set in `config.toml` only. The text goes to the site in the page address, so it ends up in your browser history (see [Privacy](#privacy)).

### Environment variables

- `QSS_MODE`: start in `region` or `window`, or capture straight away with `screen`, `allCombined` or `allSeparate`
- `QSS_ACTION`: pre-set actions (see above)
- `QSS_FORMAT`: file type for this run, same as `--format`
- `QSS_CLIPBOARD`: `image`, `path` or `none`, same as `--clipboard`
- `QSS_METADATA`: `strip` or `keep`, same as `--metadata`
- `QSS_CURSOR`: `show` or `hide`, same as `--cursor`
- `QSS_BAR`: `bottom`, `top`, `left` or `right`, same as `--bar`
- `QSS_DETECT`: `on` or `off`, same as `--detect`
- `QSS_ENGINES`: image search engines, same as `--engines`
- `QSS_SAVE_DIR`: the folder to save in, same as `--dir`
- `QSS_NAME`: `date` or `random`, same as `--name`
- `QSS_EXPIRY`: `1h`, `12h`, `24h` or `72h`, same as `--expiry`
- `QSS_RATIO`: `free` or `W:H`, same as `--ratio`
- `QSS_UPSCALE`: `off`, `auto` or `always`, same as `--upscale`
- `QSS_CORNERS`: pixels, `N%`, `auto` or `off`, same as `--corners`
- `QSS_SIZE_GRADIENT`: `on` or `off`, same as `--size-gradient`
- `QSS_SIZE_GRADIENT_SPEED`: a number above 0, same as `--size-gradient-speed`
- `QSS_OCR_PROVIDER`, `QSS_OCR_MODEL`, `QSS_OCR_ENDPOINT`, `QSS_OCR_PROMPT`, `QSS_OCR_API_KEY_ENV`, `QSS_OCR_TIMEOUT`, `QSS_OCR_TIDY`: override the `[ocr]` settings in `config.toml`
- `QS_DISABLE_DMABUF=1`: fixes a blank overlay on Nvidia Vulkan (see Troubleshooting)

These used to start with `HQF_` and the helper programs with `hqf-`. The old `HQF_` names still work; a `QSS_` one wins if both are set. The helpers are now `qss-ocr`, `qss-copy`, `qss-upload`, `qss-edit`, `qss-detect`, `qss-qr` and `qss-sync-theme`, so point a Noctalia hook or script that called `hqf-sync-theme` or `hqf-ocr` at the new name.

## Noctalia theme sync

The overlay can follow your wallpaper colours through [Noctalia](https://github.com/Ronin-CK/Noctalia).

1. Build the sync tool (`cargo build --release` in the repo), or use `qss-sync-theme` from the Nix package. It rewrites only colour keys already in `$XDG_CONFIG_HOME/qsshot/config.toml`, so put the keys you want synced there first. A config managed by Home Manager is read-only and can't be synced.
2. Add it to the `wallpaperChange` hook in `~/.config/noctalia/settings.json`:
    ```json
    "hooks": {
        "enabled": true,
        "wallpaperChange": "/path/to/qsshot/target/release/qss-sync-theme"
    }
    ```
3. Optional: to let the toggle buttons follow the theme, delete or comment out the `background` key under `[toggle]` in `config.toml`.

## Troubleshooting

### Grey or blank overlay on Nvidia

This happens with the Vulkan renderer (`WLR_RENDERER=vulkan`, `QSG_RHI_BACKEND=vulkan`). It is a DMABUF modifier problem in Quickshell on Nvidia. Launch with `--no-dmabuf` (this sets `QS_DISABLE_DMABUF=1`):

```lua
hl.bind(mainMod .. " + SHIFT + S", hl.dsp.exec_cmd("qsshot --no-dmabuf"))
```

```ini
bind = SUPER SHIFT, S, exec, qsshot --no-dmabuf
```

## License and credits

MIT License. See [LICENSE](LICENSE).

- **HyprQuickshot** © 2025 JamDon2: the original project this grew from.
- **HyprQuickFrame** © 2026 Chandra Kant (Ronin-CK): the base this fork builds on, including the Quickshell UI and editor mode.
- **qsshot additions** © 2026 gravesxe: multi-monitor capture, Lens, OCR, combinable actions and hover tips.

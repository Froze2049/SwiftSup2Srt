#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Sup2Srt"
RAW_VERSION="${APP_VERSION:-1.0.0}"
VERSION="${RAW_VERSION#v}"
if [[ -z "$VERSION" ]]; then
  VERSION="1.0.0"
fi
BUILD_NUM="${BUILD_NUMBER:-1}"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
UNIVERSAL=false
if [[ "${REGENERATE_ICON:-0}" == "1" || "${REGENERATE_ICON:-false}" == "true" ]]; then
  REGENERATE_ICON=true
else
  REGENERATE_ICON=false
fi

for arg in "$@"; do
  case "$arg" in
    --universal)
      UNIVERSAL=true
      ;;
    --regenerate-icon)
      REGENERATE_ICON=true
      ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: $0 [--universal] [--regenerate-icon]" >&2
      exit 2
      ;;
  esac
done

cd "$ROOT_DIR"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

if [[ "$UNIVERSAL" == "true" ]]; then
  echo "Building Universal Binary (arm64 + x86_64)..."
  swift build -c release --arch arm64 --arch x86_64
  BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/${APP_NAME}"
else
  echo "Building native release binary..."
  swift build -c release
  BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
fi

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
chmod +x "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

# Embed macOS AppIcon.icns (prefer prebuilt .icns; regenerate from SVG if needed)
ICON_SVG="$ROOT_DIR/Resources/AppIcon.svg"
ICON_ICNS="$ROOT_DIR/Resources/AppIcon.icns"
DEST_ICNS="$APP_BUNDLE/Contents/Resources/AppIcon.icns"

generate_icns_from_svg() {
  local svg_path="$1"
  local out_icns="$2"
  local tmp_dir
  tmp_dir="$(mktemp -d)"
  local base_png="$tmp_dir/icon_1024.png"

  if command -v swift >/dev/null 2>&1; then
    local renderer_swift="$tmp_dir/render_svg.swift"
    cat > "$renderer_swift" << 'SWIFT'
import AppKit
import Foundation
import WebKit

let args = CommandLine.arguments
guard args.count == 3 else {
    fputs("Usage: render_svg <input.svg> <output.png>\n", stderr)
    exit(2)
}

let svgURL = URL(fileURLWithPath: args[1])
let outURL = URL(fileURLWithPath: args[2])

guard let svgText = try? String(contentsOf: svgURL, encoding: .utf8) else {
    fputs("Failed to read SVG: \(svgURL.path)\n", stderr)
    exit(1)
}

final class SVGRenderer: NSObject, WKNavigationDelegate {
    let window: NSWindow
    let webView: WKWebView
    let outURL: URL
    var didFinish = false

    init(outURL: URL) {
        self.outURL = outURL
        let frame = NSRect(x: 0, y: 0, width: 1024, height: 1024)
        let config = WKWebViewConfiguration()
        self.webView = WKWebView(frame: frame, configuration: config)
        self.window = NSWindow(
            contentRect: NSRect(x: -4096, y: -4096, width: 1024, height: 1024),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        super.init()
        self.webView.navigationDelegate = self
        self.webView.setValue(false, forKey: "drawsBackground")
        self.window.isOpaque = false
        self.window.backgroundColor = .clear
        self.window.contentView = self.webView
        self.window.orderBack(nil)
    }

    func render(svg: String) {
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          html, body {
            margin: 0;
            padding: 0;
            width: 1024px;
            height: 1024px;
            background: transparent;
            overflow: hidden;
          }
          body > svg {
            width: 1024px;
            height: 1024px;
            display: block;
          }
        </style>
        </head>
        <body>\(svg)</body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let snapConfig = WKSnapshotConfiguration()
            snapConfig.rect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
            snapConfig.snapshotWidth = 1024
            snapConfig.afterScreenUpdates = true
            webView.takeSnapshot(with: snapConfig) { image, error in
                if let error = error {
                    fputs("WKWebView snapshot error: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
                guard
                    let image = image,
                    let tiff = image.tiffRepresentation,
                    let rep = NSBitmapImageRep(data: tiff),
                    let png = rep.representation(using: .png, properties: [:])
                else {
                    fputs("Failed to encode PNG from WKWebView snapshot\n", stderr)
                    exit(1)
                }
                do {
                    try png.write(to: self.outURL)
                    self.didFinish = true
                    exit(0)
                } catch {
                    fputs("Failed to write PNG: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fputs("WKWebView navigation failed: \(error.localizedDescription)\n", stderr)
        exit(1)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fputs("WKWebView provisional navigation failed: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let renderer = SVGRenderer(outURL: outURL)
renderer.render(svg: svgText)

DispatchQueue.main.asyncAfter(deadline: .now() + 15.0) {
    if !renderer.didFinish {
        fputs("WKWebView SVG render timed out\n", stderr)
        exit(1)
    }
}

app.run()
SWIFT
    swift "$renderer_swift" "$svg_path" "$base_png" || true
  fi

  if [[ ! -s "$base_png" ]] && command -v rsvg-convert >/dev/null 2>&1; then
    rsvg-convert -w 1024 -h 1024 "$svg_path" -o "$base_png" || true
  fi

  if [[ ! -s "$base_png" ]]; then
    rm -rf "$tmp_dir"
    return 1
  fi

  # Normalize to exact 1024x1024 (Retina takeSnapshot may output 2048x2048) while preserving alpha
  sips -z 1024 1024 "$base_png" --out "$base_png" >/dev/null

  # Explicitly normalize to standard sRGB color profile if available
  if [[ -f "/System/Library/ColorSync/Profiles/sRGB Profile.icc" ]]; then
    sips --matchTo "/System/Library/ColorSync/Profiles/sRGB Profile.icc" "$base_png" --out "$base_png" >/dev/null
  fi

  # Validate rendered icon dimensions and alpha channel (transparent corners, opaque center)
  local validator_swift="$tmp_dir/validate_icon.swift"
  cat > "$validator_swift" << 'SWIFT'
import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: validate_icon <icon.png>\n", stderr)
    exit(2)
}

let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let data = try? Data(contentsOf: url),
      let rep = NSBitmapImageRep(data: data) else {
    fputs("Error: Failed to load icon PNG for validation: \(url.path)\n", stderr)
    exit(1)
}

guard rep.pixelsWide == 1024 && rep.pixelsHigh == 1024 else {
    fputs("Error: Expected 1024x1024 icon PNG, got \(rep.pixelsWide)x\(rep.pixelsHigh)\n", stderr)
    exit(1)
}

func alphaByte(x: Int, y: Int) -> Int? {
    guard let color = rep.colorAt(x: x, y: y) else { return nil }
    return Int((color.alphaComponent * 255.0).rounded())
}

let corners = [(5, 5), (1018, 5), (5, 1018), (1018, 1018)]
for (x, y) in corners {
    guard let alpha = alphaByte(x: x, y: y) else {
        fputs("Error: Failed to read pixel alpha at corner (\(x),\(y))\n", stderr)
        exit(1)
    }
    guard alpha == 0 else {
        fputs("Error: Expected transparent corner alpha == 0 at (\(x),\(y)), got \(alpha)\n", stderr)
        exit(1)
    }
}

guard let centerAlpha = alphaByte(x: 512, y: 512) else {
    fputs("Error: Failed to read pixel alpha at center (512,512)\n", stderr)
    exit(1)
}
guard centerAlpha >= 240 else {
    fputs("Error: Expected opaque center alpha >= 240 at (512,512), got \(centerAlpha)\n", stderr)
    exit(1)
}
SWIFT

  if ! swift "$validator_swift" "$base_png"; then
    echo "Error: Generated icon failed pixel validation: $base_png" >&2
    rm -rf "$tmp_dir"
    return 1
  fi

  local iconset="$tmp_dir/AppIcon.iconset"
  mkdir -p "$iconset"
  sips -z 16 16     "$base_png" --out "$iconset/icon_16x16.png" >/dev/null
  sips -z 32 32     "$base_png" --out "$iconset/icon_16x16@2x.png" >/dev/null
  sips -z 32 32     "$base_png" --out "$iconset/icon_32x32.png" >/dev/null
  sips -z 64 64     "$base_png" --out "$iconset/icon_32x32@2x.png" >/dev/null
  sips -z 128 128   "$base_png" --out "$iconset/icon_128x128.png" >/dev/null
  sips -z 256 256   "$base_png" --out "$iconset/icon_128x128@2x.png" >/dev/null
  sips -z 256 256   "$base_png" --out "$iconset/icon_256x256.png" >/dev/null
  sips -z 512 512   "$base_png" --out "$iconset/icon_256x256@2x.png" >/dev/null
  sips -z 512 512   "$base_png" --out "$iconset/icon_512x512.png" >/dev/null
  cp "$base_png" "$iconset/icon_512x512@2x.png"

  iconutil -c icns "$iconset" -o "$out_icns"
  rm -rf "$tmp_dir"
}

if [[ "$REGENERATE_ICON" != "true" && -f "$ICON_ICNS" ]]; then
  cp "$ICON_ICNS" "$DEST_ICNS"
elif [[ -f "$ICON_SVG" ]]; then
  if generate_icns_from_svg "$ICON_SVG" "$DEST_ICNS"; then
    if [[ "$REGENERATE_ICON" == "true" ]]; then
      cp "$DEST_ICNS" "$ICON_ICNS"
    fi
  elif [[ -f "$ICON_ICNS" ]]; then
    echo "Warning: Icon regeneration failed; falling back to existing $ICON_ICNS" >&2
    cp "$ICON_ICNS" "$DEST_ICNS"
  else
    echo "Error: Failed to generate AppIcon.icns from $ICON_SVG and no fallback $ICON_ICNS exists" >&2
    exit 1
  fi
elif [[ -f "$ICON_ICNS" ]]; then
  cp "$ICON_ICNS" "$DEST_ICNS"
else
  echo "Error: Neither $ICON_ICNS nor $ICON_SVG exists" >&2
  exit 1
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.sup2srt.macos</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUM}</string>
    <key>LSMinimumSystemVersion</key>
    <string>11.5</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>sup</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>Blu-ray PGS Subtitle</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
        </dict>
    </array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_BUNDLE"

echo "Built app bundle: $APP_BUNDLE"

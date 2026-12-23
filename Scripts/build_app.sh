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

if [[ "${1:-}" == "--universal" ]]; then
  UNIVERSAL=true
fi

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

  if command -v rsvg-convert >/dev/null 2>&1; then
    rsvg-convert -w 1024 -h 1024 "$svg_path" -o "$base_png" || true
  fi

  if [[ ! -s "$base_png" ]] && command -v swift >/dev/null 2>&1; then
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
    let webView: WKWebView
    let outURL: URL
    var didFinish = false

    init(outURL: URL) {
        self.outURL = outURL
        let config = WKWebViewConfiguration()
        self.webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 1024), configuration: config)
        super.init()
        self.webView.navigationDelegate = self
        self.webView.setValue(false, forKey: "drawsBackground")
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

  if [[ ! -s "$base_png" ]]; then
    rm -rf "$tmp_dir"
    return 1
  fi

  # Normalize to exact 1024x1024 (Retina takeSnapshot may output 2048x2048) while preserving alpha
  sips -z 1024 1024 "$base_png" --out "$base_png" >/dev/null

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

if [[ -f "$ICON_SVG" && ( ! -f "$ICON_ICNS" || "$ICON_SVG" -nt "$ICON_ICNS" ) ]]; then
  if ! generate_icns_from_svg "$ICON_SVG" "$DEST_ICNS"; then
    if [[ -f "$ICON_ICNS" ]]; then
      cp "$ICON_ICNS" "$DEST_ICNS"
    fi
  fi
elif [[ -f "$ICON_ICNS" ]]; then
  cp "$ICON_ICNS" "$DEST_ICNS"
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

#!/usr/bin/env swift
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk
// Regenerates the app icon: scripts/make-icon.sh (this file only draws the 1024 px master PNG).
// Usage: swift scripts/make-icon.swift out.png
import AppKit
// Draws the SerialDesk app icon: dark rounded tile, green waveform (plotter) over a terminal prompt.
let size = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let path = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(path); ctx.clip()
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [NSColor(red: 0.13, green: 0.16, blue: 0.22, alpha: 1).cgColor, NSColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
// grid
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.06).cgColor); ctx.setLineWidth(3)
for i in 1..<6 { let p = 100 + Double(i) * 824 / 6; ctx.move(to: CGPoint(x: p, y: 100)); ctx.addLine(to: CGPoint(x: p, y: 924)); ctx.move(to: CGPoint(x: 100, y: p)); ctx.addLine(to: CGPoint(x: 924, y: p)) }
ctx.strokePath()
// waveform: UART-like square pulses blending into a sine
func wave(_ color: NSColor, _ f: (Double) -> Double, width: Double) {
    ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    var first = true
    for x in stride(from: 190.0, through: 834.0, by: 2) {
        let p = CGPoint(x: x, y: f((x - 190) / 644))
        if first { ctx.move(to: p); first = false } else { ctx.addLine(to: p) }
    }
    ctx.strokePath()
}
let bits: [Double] = [1, 0, 1, 1, 0, 0, 1, 0, 1, 1]
wave(NSColor(red: 0.25, green: 0.9, blue: 0.5, alpha: 1), { t in 640 + (bits[min(9, Int(t * 10))] - 0.5) * 150 }, width: 26)
wave(NSColor(red: 1.0, green: 0.62, blue: 0.2, alpha: 1), { t in 640 + sin(t * 2 * .pi * 1.5) * 95 }, width: 18)
// prompt
let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 150, weight: .bold), .foregroundColor: NSColor.white]
NSAttributedString(string: ">", attributes: attrs).draw(at: CGPoint(x: 190, y: 235))
ctx.setFillColor(NSColor(red: 0.25, green: 0.9, blue: 0.5, alpha: 1).cgColor)
ctx.fill(CGRect(x: 320, y: 262, width: 150, height: 34))
ctx.restoreGState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

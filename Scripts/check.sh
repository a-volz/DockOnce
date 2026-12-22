#!/bin/bash
swiftc -typecheck -import-objc-header Sources/Native/Shares.h -swift-version 6 -warnings-as-errors -module-cache-path work/cache -target arm64-apple-macos15.0 -F Vendor/Sparkle.xcframework/macos-arm64_x86_64 Sources/{Core,App}/*.swift

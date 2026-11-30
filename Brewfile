brew "xcodegen"
brew "swift-format"
brew "gh"

at_exit do
  system <<~SH
    set -e
    mkdir -p Vendor
    if [ ! -d Vendor/CoreKiwix.xcframework ]; then
      echo "Fetching CoreKiwix.xcframework…"
      curl -L -o /tmp/libkiwix_xcframework.tar.gz \
        https://download.kiwix.org/release/libkiwix/libkiwix_xcframework-14.2.1-2.tar.gz
      tar -xzf /tmp/libkiwix_xcframework.tar.gz -C /tmp
      SRC=$(find /tmp/libkiwix_xcframework-14.2.1-2 -name 'CoreKiwix.xcframework' -type d | head -1)
      cp -R "$SRC" Vendor/
      for d in Vendor/CoreKiwix.xcframework/*/Headers; do
        cp Support/CoreKiwix.modulemap "$d/module.modulemap"
      done
    fi
  SH
end

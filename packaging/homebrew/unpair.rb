class Unpair < Formula
  desc "Menu bar app that disconnects idle Bluetooth devices so their batteries survive"
  homepage "https://github.com/vahid-almasi/unpair"
  url "https://github.com/vahid-almasi/unpair/archive/refs/tags/v0.1.0.tar.gz"
  sha256 "TODO"
  license "MIT"
  head "https://github.com/vahid-almasi/unpair.git", branch: "main"

  # Built from source on purpose: a locally compiled, ad-hoc signed app carries no quarantine flag,
  # so it opens without Gatekeeper prompts and without a paid Developer ID.
  # Needs macOS 13 or newer (SMAppService); Info.plist enforces it at launch.
  depends_on :macos

  def install
    ENV["VERSION"] = version.to_s
    ENV["OUT_DIR"] = (buildpath/"build").to_s
    # SwiftPM's own sandbox cannot nest inside Homebrew's build sandbox.
    ENV["SWIFT_BUILD_FLAGS"] = "--disable-sandbox"
    system "scripts/build-app.sh", "--no-zip"
    prefix.install "build/Unpair.app"
    # `unpair --status` prints paired devices and the signals Unpair sees.
    (bin/"unpair").write <<~SH
      #!/bin/bash
      exec "#{opt_prefix}/Unpair.app/Contents/MacOS/Unpair" "$@"
    SH
    chmod 0755, bin/"unpair"
  end

  def caveats
    <<~EOS
      Unpair.app was installed to:
        #{opt_prefix}/Unpair.app

      Start it with:
        open #{opt_prefix}/Unpair.app

      To find it in Launchpad and Spotlight, link it into /Applications:
        ln -sf #{opt_prefix}/Unpair.app /Applications/Unpair.app

      Then turn on "Launch at login" in Unpair's settings.
    EOS
  end

  test do
    assert_predicate prefix/"Unpair.app/Contents/MacOS/Unpair", :executable?
    plist = prefix/"Unpair.app/Contents/Info.plist"
    assert_match "NSBluetoothAlwaysUsageDescription", plist.read
    assert_match version.to_s, plist.read
    system "codesign", "--verify", prefix/"Unpair.app/Contents/MacOS/Unpair"
  end
end

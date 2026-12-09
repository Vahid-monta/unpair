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
    # Formulae cannot write to /Applications, so a helper copies the app to ~/Applications for the user.
    # A copy (not a symlink) keeps Spotlight, Launchpad and launch at login working.
    (bin/"unpair-install").write <<~SH
      #!/bin/bash
      set -euo pipefail
      dest="${1:-$HOME/Applications}"
      mkdir -p "$dest"
      if pgrep -xq Unpair; then pkill -x Unpair || true; sleep 1; fi
      rm -rf "$dest/Unpair.app"
      ditto "#{opt_prefix}/Unpair.app" "$dest/Unpair.app"
      echo "Installed $dest/Unpair.app"
      open "$dest/Unpair.app"
    SH
    chmod 0755, bin/"unpair-install"
  end

  def caveats
    <<~EOS
      Unpair.app was built into:
        #{opt_prefix}/Unpair.app

      Homebrew cannot put apps into /Applications. Copy it to ~/Applications
      (Spotlight, Launchpad and launch at login then work) and start it:
        unpair-install

      Or just run it in place:
        open #{opt_prefix}/Unpair.app

      Run `unpair-install` again after `brew upgrade unpair`.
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

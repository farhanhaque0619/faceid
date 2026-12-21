# Homebrew cask template. Put it in your own tap (homebrew-tap/Casks/glance.rb),
# then fill in the checksum. The app should be notarized.
cask "glance" do
  version "1.5.0"
  sha256 "CHANGE: printed by scripts/release.sh"

  url "https://github.com/farhanhaque0619/glance-releases/releases/download/v#{version}/Glance.dmg"
  name "Glance"
  desc "Unlock the screen with the webcam, as a convenience"
  homepage "https://github.com/farhanhaque0619/glance-releases"

  depends_on macos: ">= :sequoia"

  auto_updates true

  app "Glance.app"

  uninstall quit: "dev.glance.mac"

  # Everything Glance ever writes. The Secure Enclave or Keychain key is useless
  # without these files; "Erase All Data" in the app removes it as well.
  zap trash: [
    "~/Library/Application Support/dev.glance.mac",
    "~/Library/Preferences/dev.glance.mac.plist",
  ]
end

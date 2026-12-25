#!/bin/zsh
set -eu
cd -- "${0:A:h}"
app="${1:-$PWD/Rising.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/Info.plist"
# Optional fonts must be obtained from the upstream project by the builder.
fonts=(Fonts/*.ttf(N))
if (( ${#fonts} )); then
  mkdir -p "$app/Contents/Resources/Fonts"
  cp "${fonts[@]}" "$app/Contents/Resources/Fonts/"
fi
swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" -O DesignSystem.swift ThemeStore.swift MiniWidget.swift MiniTools.swift MiniKeys.swift MiniVoice.swift MiniAssistant.swift MiniConversation.swift CalendarPicker.swift FullDatePicker.swift PopoverUI.swift Ledger.swift Schedule.swift EditorUI.swift MonthPager.swift ModelService.swift DailyVerse.swift Diary.swift DiaryUI.swift WorkspaceData.swift WorkspaceUI.swift ProfileUI.swift BrandUI.swift -o "$app/Contents/MacOS/CalendarLedger"
"$app/Contents/MacOS/CalendarLedger" --self-test
xattr -d com.apple.FinderInfo "$app" 2>/dev/null || true
# Provide the same certificate identity for each release to preserve macOS privacy decisions across builds.
codesign --force --sign "${RISING_SIGN_IDENTITY:--}" "$app"
codesign --verify --deep --strict "$app"

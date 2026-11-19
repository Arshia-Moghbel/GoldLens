# GoldLens

<p align="center">
  <strong>A native SwiftUI app for tracking Iran's open-market gold, USD, EUR and silver rates, with local (on-device) trend analysis.</strong>
</p>

> **Status:** active development. All data comes from public [TGJU](https://www.tgju.org) endpoints and is **not** investment advice.

## Features

- Live rates for 18K gold (per gram), US dollar, euro and silver 925 (per gram)
- Price chart (7 / 14 / 30 daily closes) with trend, volatility, 14-day low and RSI
- On-device, descriptive analysis — no remote AI service, no price prediction
- Price alerts: movement above a threshold, optional 14-day high/low break, per-asset selection, cooldown and Time Sensitive delivery
- Portfolio tracker (grams of gold + dollars) valued at the current rates
- Home Screen widget, Live Activity for the gold price, Home Screen quick actions and `goldlens://` deep links
- Offline mode: the last saved rates are shown (and clearly labelled) when the network or source is unavailable
- Persian (RTL) and English interface, switchable inside the app (Settings tab) or in iOS Settings

## Requirements

- Xcode 26 or newer, iOS 26.0+
- Set your own *Development Team* for both targets (`GoldLens`, `GoldLensWidgetsExtension`)
- Keychain sharing is used to hand the chosen language to the widget. The access group is
  `<TeamID>.com.arshia.goldlens.shared`; if you change the team or bundle id, update
  `SharedWidgetPreferences` (in `ContentView.swift` and `GoldLensWidgets.swift`) and both `.entitlements` files.
- Optional: enable the *Time Sensitive Notifications* capability to make the "time-sensitive alerts" switch effective.

## Project layout

```
GoldLens/
├── GoldLens/                 App target
│   ├── GoldLens.swift        @main, app + scene delegate (quick actions)
│   ├── ContentView.swift     UI, market store, TGJU client, notifications, Live Activity
│   ├── Settings.bundle/      Settings shown in the iOS Settings app
│   └── Assets.xcassets/
└── GoldLensWidgets/          Widget + Live Activity extension
```

## Data source notes

Rates are read from `call.tgju.org/ajax.json` (live) and `api.tgju.org/.../summary-table-data/<key>` (daily history).
Keys used: `geram18`, `price_dollar_rl`, `price_eur`, `silver_925`. Gold and USD are required for a refresh to succeed;
euro and silver are optional and are simply skipped if the source does not return them.

## Build

```
open GoldLens.xcodeproj
```

Select the `GoldLens` scheme and run. CI (`.github/workflows/swift.yml`) builds the app and the widget extension without code signing.

## License

MIT — see [LICENSE](LICENSE).

## Author

Arshia Moghbel — https://github.com/Arshia-Moghbel

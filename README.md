# Sano

Sano is a native system monitor for macOS. It shows live readings in the menu bar and a full dashboard for every part of the Mac. It also keeps a local history that you can search and compare, and ask questions about.

**[Download](https://sano.mrvt.app/download/)** · [Website](https://sano.mrvt.app) · [Help](https://sano.mrvt.app/help/) · [Report a bug](https://github.com/hugomrvt/sano-app/issues/new/choose)

![Sano Overview pane](https://sano.mrvt.app/screenshots/overview.jpg)

| | |
|---|---|
| **System** | macOS 14 or later. Sensor, fan and power readings are tuned for Apple silicon. |
| **Languages** | English, French |
| **Built with** | Swift 6, SwiftUI, no third-party dependencies |
| **Includes** | App, menu bar items, WidgetKit widget, `sano` CLI, App Shortcuts, privileged fan helper |
| **History** | Local SQLite. Points every minute for 48 h, then 5-minute, hourly and daily averages, up to 1 year |
| **Export** | CSV, JSON, Parquet |
| **Download** | Signed and notarized DMG on the [releases page](https://github.com/hugomrvt/sano-app/releases/latest) |
| **License** | Apache-2.0 |

## Features

### Live resources
Processor, Memory, Graphics, Disks, Network and Power panes each have a live view and history charts. History ranges run from 1 hour to 1 year.
- **Processor:** per-core load for efficiency and performance cores.
- **Memory:** pressure, swap and page states.
- **Power:** whole-Mac power draw and CPU/GPU frequencies.

![Processor pane](https://sano.mrvt.app/screenshots/cpu.jpg)

### Sensors and thermal map
Sensors lists every temperature, voltage, current and power rail the Mac exposes. It groups them into thermal zones and shows a trend for each sensor. The thermal map draws the readings on a schematic of the Mac's chassis.

![Thermal map](https://sano.mrvt.app/screenshots/thermal-map.jpg)

### Fans
Fans shows live fan speeds and has a curve editor and on-demand cooling, plus rules that react to temperature. Fan control runs through a privileged helper that you approve in macOS. When Sano quits, the fans return to automatic control.

![Fans pane](https://sano.mrvt.app/screenshots/fans.jpg)

### Analytics and Insights
Analytics has four views (Timeline, Compare, Correlation and Activity) and lets you add notes to the timeline.

Insights computes facts from the history, such as durations, averages and correlations. On Macs with Apple Intelligence, the on-device model writes them up as plain sentences. Without it, the same facts appear as fixed sentences. Nothing leaves the Mac.

![Analytics](https://sano.mrvt.app/screenshots/analytics.jpg)
![Insights](https://sano.mrvt.app/screenshots/insights.jpg)

### Alerts
- **Rules** for temperature, disk space and sustained load, with hold times and cooldowns.
- **Incident journal:** each incident is recorded with the readings and top processes captured at that moment.
- **Network watch:** flags new listening ports and outbound connections to new hosts, at most once per process per day.
- **Notifications:** actionable notifications, plus an optional webhook per rule.

### More panes
Battery, Processes, Connections, System and Privacy complete the dashboard.

| Memory | Graphics | Battery |
|---|---|---|
| ![Memory](https://sano.mrvt.app/screenshots/memory.jpg) | ![Graphics](https://sano.mrvt.app/screenshots/gpu.jpg) | ![Battery](https://sano.mrvt.app/screenshots/battery.jpg) |

## Menu bar, widget and automation

- **Menu bar:** choose which modules appear, plus their order and style. They can show as one combined item or as separate items. Click one for a live panel.
- **Widget:** shows CPU, memory, temperature, battery or network as its primary reading. It reads snapshots from the running app through a shared App Group.
- **Shortcuts:** search for Sano to read CPU load, the hottest sensor, top processes or battery health, or to open a pane.
- **Deep links:** `sano://pane/<id>` opens a pane, for example `sano://pane/sensors`.
- **CLI:**

```sh
swift build
.build/debug/sano now --json                     # current readings (needs a recent snapshot)
.build/debug/sano history cpuTotalLoad --range 24h
.build/debug/sano open sensors
.build/debug/sano --help                         # commands and pane names
```

## Privacy

Sano reads sensors and system counters on the device. It keeps measurements in `~/Library/Application Support/Sano/`, and there is no account and no server. Update checks, public IP lookups and alert webhooks are opt-in. Host name lookups go to your DNS server. The Privacy pane lists everything that can connect out.

![Privacy pane](https://sano.mrvt.app/screenshots/privacy.jpg)

## Build from source

You need Xcode with Swift 6. Build and test the package with `swift build` and `swift test`.

To build the full app on Apple silicon:
1. Install [XcodeGen](https://github.com/yonaskolb/XcodeGen).
2. Run `bash build-app.sh`. It creates `Sano.app` with the widget and the fan helper.
3. Copy `Sano.app` to `/Applications` and open it. Fan control only works from `/Applications`.

Without a signing team the build is signed ad hoc. To sign with your own Apple team, put `DEVELOPMENT_TEAM=<TeamID>` in a `signing.env` file at the root. Live widget data needs the app and the widget signed for the same App Group, and fan control needs a team-signed build that you approve in macOS.

`scripts/release.sh` builds the signed and notarized DMG; the header of the script lists what it needs.

## Support

Read [Help](https://sano.mrvt.app/help/) first. Bugs and feature requests go to [GitHub Issues](https://github.com/hugomrvt/sano-app/issues).

## License

Sano is released under the [Apache License 2.0](LICENSE).

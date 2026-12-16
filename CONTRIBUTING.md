# Contributing

Bug reports, hardware reports and half-finished ideas are all welcome. Trying EchoPoint on a Mac we haven't tested is already a real contribution.

## Set up

```bash
swift build
swift test
scripts/make-app.sh && open build/EchoPoint.app
```

The tests use a simulated room (`Tests/SonarCoreTests/RoomSimulator.swift`), so you can work on tracking without any special hardware.

## Where things are

| Path | What it does |
|---|---|
| `Sources/SonarCore/ProbeSignal.swift`, `ChannelEstimator.swift` | Builds the probe sound and turns the mic signal into echoes by distance |
| `Sources/SonarCore/DeskTracker.swift` | Echoes → hand movement |
| `Sources/SonarCore/StrokeControl.swift` | Hand movement → strokes, diagonals, swipes |
| `Sources/SonarCore/PointerAim.swift` | Pull toward buttons, remembering where the pointer rested |
| `Sources/SonarCore/PokeDetector.swift` | Jab-and-return click, experimental: doesn't work with a real hand yet |
| `Sources/SonarCore/RestClick.swift` | Hold still to click |
| `Sources/SonarCore/TapDetector.swift` | Desk taps |
| `Sources/SonarCore/HeadTracker.swift`, `LeanDetector.swift` | Earlier leaning experiments, not used by the app |
| `Sources/EchoPoint/` | The macOS app: audio, pointer, window |

## Testing against a real recording

```bash
ECHOPOINT_RECORD=/tmp/mic.f32 build/EchoPoint.app/Contents/MacOS/EchoPoint
DEPTH=1 .build/release/EchoPoint --desk-replay /tmp/mic.f32 <your mic's sample rate>
```

The first command saves **everything the mic hears**, including speech. Keep recordings on your machine, delete them when you're done, and never attach them to an issue or pull request. `DEPTH=1` includes the stroke handling the app uses.

## Pull requests

- Add or update a test when you change tracking behavior.
- Say which Mac you tried it on, and what got better or worse.
- Keep the probe between 16 and 19.4 kHz by default. Never ship something people will hear without asking them first.
- Nothing should leave the user's Mac.

<h1 align="center">EchoPoint</h1>
<p align="center"><b>Move your Mac's pointer by moving your hand. No camera.</b></p>

<p align="center"><a href="https://github.com/powerpratik/echopoint/blob/main/docs/echopoint.mp4"><img src="docs/echopoint.webp" alt="Animated explainer: an iMac's speakers send out sound, the microphone hears it bounce off a hand, and the pointer on screen follows the hand sideways, up, down and diagonally." width="100%"></a></p>
<p align="center"><sub>An animation of how it works, not a recording. The desk tap it shows is now off by default, because it misfires. <a href="https://github.com/powerpratik/echopoint/blob/main/docs/echopoint.mp4">Watch it with sound (46 s)</a></sub></p>

<p align="center">
<a href="https://github.com/powerpratik/echopoint/actions/workflows/test.yml"><img src="https://github.com/powerpratik/echopoint/actions/workflows/test.yml/badge.svg" alt="tests"></a>
<img src="https://img.shields.io/badge/camera-not%20used-5eead4" alt="camera: not used">
<img src="https://img.shields.io/badge/macOS-26%2B-a5b4fc" alt="macOS 26+">
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-fda4af" alt="MIT license"></a>
</p>

**EchoPoint turns an iMac into a sonar.** Its speakers play a very high-pitched sound, its microphone listens for the echo off your hand, and the pointer follows. No camera, no wearable, nothing to buy.

> **Early and experimental.** It moves the pointer smoothly, but it doesn't replace a mouse yet. So far it has been tried on one iMac M4 by one person. That's where you come in: [try it on your Mac](https://github.com/powerpratik/echopoint/issues/new?template=mac-report.md) or [pick up an issue](https://github.com/powerpratik/echopoint/issues).

## What it can do

| You do this | The pointer does this |
|---|---|
| Slide your hand left or right | Moves left or right |
| Push toward the screen, or pull back | Moves up or down, like a mouse on a desk |
| Move at an angle | Moves diagonally |
| Swipe quickly | Keeps gliding after your hand stops. Bring your hand back and swipe again |
| Slow down near a button | Gets gently pulled onto it |
| Hold still on a button *(off by default)* | Clicks after about a second, with a ring counting down |

Your real mouse and keyboard always win: touch either one and EchoPoint steps aside.

## Try it

You need an iMac with Apple silicon, macOS 26 or later, and Xcode 26 or later.

```bash
git clone https://github.com/powerpratik/echopoint.git
cd echopoint
scripts/make-app.sh
open build/EchoPoint.app
```

1. Allow the **microphone**. That's how it hears the echoes.
2. Click **Allow clicks…** to grant Accessibility, which clicking and the pull toward buttons need.
3. Hold your hand in front of the screen and slide it sideways. The window shows your motion as a joystick, next to the two echo speeds it is worked out from.
4. Adjust the **Left / right** and **Up / down** sliders until it feels right.

**About the sound:** it sits between 16 and 19.4 kHz. Many adults can't hear that, but children, some adults and pets may. If anyone nearby is bothered, quit the app.

## How it works

```mermaid
flowchart LR
  A["Two speakers<br/>16–19.4 kHz tones"] --> B["Echo off your hand"]
  B --> C["One microphone"]
  C --> D["Echo by distance,<br/>375 times a second"]
  D --> E["Drop everything<br/>that isn't moving"]
  E --> F["Phase change =<br/>hand speed"]
  F --> G["Pointer"]
```

- **Each speaker plays its own set of tones,** so one microphone can tell the two echo paths apart.
- **Sideways:** one path gets longer while the other gets shorter. **Push or pull:** both change together.
- **Only changes count.** Comparing each moment with 21 ms earlier removes the desk, the walls and you sitting still.
- **The phase of the echo** shows movement far smaller than the sound's roughly 2 cm wavelength, which is what makes it smooth.

## How well it follows, measured

Recorded test moves from one person on one iMac M4 (a finger, a spoon and leaning), replayed through the app's current movement code:

| Motion | Pointer went the right way | Mostly in that direction | Didn't register |
|---|---|---|---|
| Push / pull | 16 of 16 | 12 of 16 | 0 |
| Left / right | 17 of 24 | 16 of 24 | 6 |
| Raise / lower | 12 of 24 | 6 of 24 | 12 |

Raising your hand is the weakest signal, so push and pull for up and down. Leaning in or out moved the pointer 8 times out of 8, which you usually don't want. Nodding never did.

These are small tests, and the code was tuned partly on the same recordings. Diagonals have only been measured in simulation, where the pointer was typically 7° off the hand's direction.

**Known limits**
- Leaning toward or away from the screen also moves the pointer, because it sounds just like a push.
- It can't follow where your head is turned or where you're looking.
- Reaching sideways past a speaker bends the path, because both echoes really do get longer there.
- It pauses while another app uses the mic for dictation or calls.
- There's no proven click yet. Holding still on a button is the one to try, but it's new and has only had automated tests. Desk taps misfire, and jabbing toward the screen doesn't work with a real hand yet: it caught 83 of 96 simulated jabs, then none in the first real session.

## Privacy

There's no camera code and no network code. Sound is processed in memory and thrown away. It is only saved if you start the app with the developer setting `ECHOPOINT_RECORD`. With Accessibility on, EchoPoint reads the type and position of buttons near the pointer, never their text.

## Help wanted

- **Try another Mac.** MacBooks and older iMacs have different speakers and mics. Does it work at all?
- **A dependable click** that doesn't nudge the pointer.
- **Tell leaning from pushing,** so shifting in your chair doesn't move the pointer.
- **Lean to scroll,** for long sessions when holding your hand up gets tiring.
- **Windows or Linux:** the tracking in `SonarCore` is mostly plain Swift.

See [CONTRIBUTING.md](CONTRIBUTING.md) to get started. The tests run on a simulated room, so you don't need an iMac to improve the tracking.

## Earlier work

Sensing movement with sound has a solid research history. If this interests you, read [SoundWave](https://doi.org/10.1145/2207676.2208331) (2012), [FingerIO](https://doi.org/10.1145/2858036.2858580) (2016), [LLAP](https://doi.org/10.1145/2973750.2973764) (2016) and [Strata](https://doi.org/10.1145/3081333.3081356) (2017). EchoPoint is an attempt to make the idea into something you can use at a desk.

## License

[MIT](LICENSE)

# Commercial Breaker

A community project for watching sports with fewer audible commercials. Commercial Breaker
uses a native macOS companion, a Safari extension, and Gemini audio detection.
It is an early development project, not a production release.

## Viewing modes

- **Mac playback:** keep the stream on your computer; mute confirmed commercials
  and restore sound on confirmed program return. You can work in other apps.
- **TV via AirPlay:** listen through the Mac microphone while the stream plays
  on TV, move a confirmed break to muted Mac playback, then return to TV when
  the program is confirmed.

Both modes release mute after three minutes and continue detecting. The current
system tap captures and mutes all Mac playback audio, including other apps.
Audio samples go to Google Vertex Gemini. TV mode can include nearby voices.

## Current state

Native v0.2.58 and Safari extension source v0.2.22. v0.2.51 (Gemini outage retries) ran a
live UFC night on November 14. v0.2.52 retries startup and Stop's return to TV once when
focus bounces back to Commercial Breaker, and v0.2.53 stops promos alone from confirming a
break; v0.2.53 ran every session from November 15 to November 21, all of them started on November 15
in both modes, but its logs haven't been checked against either change. v0.2.54 returns a break to the TV when the Mac's
capture stays silent for about 30 seconds, and v0.2.55 retries an incomplete Gemini answer
instead of stopping detection; v0.2.55, which carries both, ran live from November 22 to 27.
v0.2.56 skips an AirPlay break or return, instead of taking focus, while someone is using
another app, and ran live on November 29; v0.2.57 stops counting Commercial Breaker's own
window as another app, and v0.2.58 extends the skip to TV recovery after a failure. v0.2.50 adds the app icon. AirPlay has been working well
in personal use; Nick also confirmed Mac playback and the v0.2.44 startup fix
working on October 18, and a live v0.2.45 start with the standalone setup
(see below). v0.2.46 removes unused features: the app now has Automatic and
AirPlay tabs only. v0.2.47 uses Gemini 3.7 Flash and logs the model the worker
reports. Its break/return cycles are not yet user-verified. Sports-themed ads
can cause false returns. Packaged extension attachment still needs reload testing.

## Development

Open `CommercialBreaker.xcodeproj` and select **CommercialBreaker**, the only target.
Use a full Xcode installation and configure your own signing team.

```sh
xcodebuild -project CommercialBreaker.xcodeproj -scheme CommercialBreaker \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath build/ci CODE_SIGNING_ALLOWED=NO build
node --test Tests/gemini-audio/*.test.mjs Tests/safari/*.test.cjs
python3 -m unittest discover -s Tests -p 'test_*.py'
npm run lint
Tests/run-native-tests.sh
```

The build command checks compilation without signing; running with macOS
permissions requires a signed build. See the [native runbook](MacAudioProbe/README.md)
and [extension setup](SafariExtension/README.md) for current local operation.

### Gemini setup

Detection runs a Node worker from this checkout and sends audio to Google Vertex
AI. You need Node 24, a Google Cloud project with the Vertex AI API enabled, and
Application Default Credentials. Commercial Breaker does not use Gemini API keys.

```sh
nvm install                            # Node 24, from .nvmrc
npm ci                                 # --omit=dev if this checkout only runs the app
cp .env.example .env                   # then set GOOGLE_CLOUD_PROJECT
gcloud auth application-default login
```

If starting detection reports a setup failure right after a pull, rebuild the app from this checkout.

Don't run `npm ci`, `npm install` or anything else that changes `node_modules` during a
live session: the worker loads its packages from there. `--omit=dev` leaves out the lint
tooling, which only development needs.

The app finds Node 24 under `~/.nvm/versions/node` and reads `.env` and
`node_modules` from the checkout it was built from. If setup is incomplete,
starting detection reports what is missing; recording continues.

Application Default Credentials are shared by every app on the Mac, including
their quota project. If another project sets it, add `GOOGLE_CLOUD_QUOTA_PROJECT`
to `.env` (see `.env.example`) so Commercial Breaker is metered against its own project.

## Repository map

| Directory | Responsibility |
| --- | --- |
| `MacAudioProbe/` | Active Swift app, capture, routing and automatic policy |
| `SafariExtension/` | DIRECTV AirPlay correction, on-page AirPlay button and Paramount+ relay capture |
| `Tools/` | Runtime classifiers, prompts and relay helpers; evaluation tools; app icon rendering |
| `Tests/` | Offline behavior and regression tests |
| `docs/` | Contributor workflow and cleanup plan |
| `Experiments/` | Findings and historical evidence; not used at runtime |

See [contributing](CONTRIBUTING.md) and the [cleanup roadmap](docs/roadmap.md).
Old setup and feasibility notes, including the removed tvOS prototype, are
preserved in the [prototype archive](docs/archive/prototype-overview.md).

## License

MIT, copyright No Hands Stack LLC. Third-party software retains its own license.

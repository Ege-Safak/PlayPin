<p align="center">
  <img src="Screenshots/cards.png" width="301" height="353" alt="PlayPin in Cards mode with separate playback controls for Brave and Spotify">
</p>

<p align="center">
  <a href="https://buymeacoffee.com/egesafak"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" width="132" alt="Buy me a coffee"></a>
</p>

# PlayPin

PlayPin keeps playback controls in your Mac’s menu bar, even when the music stops.

macOS 27.3 replaced the Now Playing menu bar item with a Live Activity that disappears five seconds after playback is paused. I built PlayPin as a lightweight alternative.

**Click** the play circle to open the controls, **right-click** to play or pause. Turn off **Show Menu on Click** to swap those actions.

**Middle-click** the play circle to toggle playback with either setting.

While the controls are open, press **Space** to play or pause, **←** or **→** to seek five seconds back or forward. **Middle-click** a card to play or pause that source.

Click the time on the right to switch between remaining and total time.

## Installation

PlayPin requires macOS 14 or later. The prebuilt app is signed and notarized.

To build from source, install Xcode with Swift 6 and run `./build.sh` from the project folder.

Move `PlayPin.app` to **Applications** and open it.

PlayPin has no Dock icon. Choose **Open at Login** if you want it to start with your Mac.

## Resource use

PlayPin 0.3 is a **1.3 MB download**. On a M4 Mac (macOS 27.3), it averaged **under 0.1% of one CPU core** with the menu closed. Memory use settled at **28 MB** after cards were opened and closed 100 times.

## Playback and permissions

PlayPin uses Apple’s private MediaRemote framework to read and control playback.

When another player is active, macOS may ask for **Automation** permission so PlayPin can control the selected player directly.

## Development

Run `./test.sh` to test PlayPin. After building, run `./test.sh --menu --live --routing` for the full test suite.

## Support

If you enjoy using PlayPin, you can [buy me a coffee](https://buymeacoffee.com/egesafak).

## License

PlayPin is licensed under the [GNU General Public License v3.0](LICENSE) (`GPL-3.0-only`).

PlayPin uses a modified version of [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter), licensed under the [BSD 3-Clause license](Bridge/LICENSE).

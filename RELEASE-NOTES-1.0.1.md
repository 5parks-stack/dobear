# DoBear 1.0.1

A small update that fixes two problems with times.

- A new calendar event could end later than it should. Dragging out 13:00 to 14:00 now gives exactly that, and a new event is one hour long.
- **Edit time** on a suggested plan could open at the current time. It now opens at the suggested time.

If you added events with 1.0, check that they end when you expect.

## Install or update

Quit DoBear first, then paste this into Terminal:

```sh
curl -fsSL https://dobear.app/install.sh | sh
```

Or download `DoBear-1.0.1.zip` below, unzip it and move `DoBear.app` to Applications, replacing the old one. DoBear is not notarised, so macOS blocks the first launch of a browser download: open it once, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

Your planner stays as it is. macOS asks for permissions again after an update.

Needs macOS 15 or later. Universal app for Apple Silicon and Intel. DoBear is still in beta.

## Checksum

SHA-256 (DoBear-1.0.1.zip): `ecf485cb420bd68aacbd77961f2cb0b33ebffc51a04f68aebdcdca005c267a74`

Found a problem? Email hello@dobear.app or dobearapp@proton.me, or open an issue: https://github.com/5parks-stack/dobear/issues

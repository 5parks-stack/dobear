# Security

## Reporting a problem

Please report security problems privately through GitHub's private vulnerability reporting: open the [Security tab](https://github.com/5parks-stack/dobear/security) of this repository and click **Report a vulnerability**. You can also email [hello@dobear.app](mailto:hello@dobear.app) or [dobearapp@proton.me](mailto:dobearapp@proton.me). Please do not open a public issue for a security problem.

Include the DoBear version, your macOS version, the steps to reproduce and what an attacker could do. You will get a reply as soon as possible. This is a small project run in spare time, so there is no bug bounty.

## Supported versions

Only the latest release on the Releases page gets fixes.

## In scope

- **The local extension bridge.** DoBear listens on `127.0.0.1:47823` for the Chrome extension. Pairing uses a short one-time code and then a per-browser secret. Reports about other websites, extensions or local programs reading the block list, reporting activity or unlocking a blocked site are in scope.
- **Data files.** DoBear keeps your data in `~/Library/Application Support/DoBear/` and the browser pairing secret in your login Keychain. Reports about these files being exposed to other users or written somewhere unexpected are in scope.
- **AI context sharing.** When the Coach is on, DoBear decides what is sent to Claude Code, Codex or LM Studio based on your sharing settings. Reports where private goals, calendars, tags or anything you turned off are sent anyway, or where the request preview does not match what is sent, are in scope.

## Out of scope

- Software that already runs as your user account and can read your files, Keychain or Chrome profile.
- The services behind Claude Code, Codex and LM Studio, which have their own security processes.
- macOS asking for permissions again after an update (expected with ad-hoc signing).

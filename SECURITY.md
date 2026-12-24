# Reporting security issues

**Please keep suspected vulnerabilities out of public issues, discussions and pull requests.**

**Active security contact** — **bridge-security@hamzamemon.me**. Please email us with the subject `Bridge security report`. For sensitive findings, start with a brief summary and arrange a secure way to share details.

On the official Bridge repository, open **Security → Advisories → Report a vulnerability** if available. Confirm that the form is for a private report before entering details. See [GitHub's private reporting guide](https://docs.github.com/en/code-security/security-advisories/guidance-on-reporting-and-writing-information-about-vulnerabilities/privately-reporting-a-security-vulnerability).

Include the Bridge build or source tree ID, macOS version, affected component, impact and minimal reproduction steps. Use synthetic examples and placeholder addresses. Omit personal audio, access tokens, device IDs, network identifiers and private presets. Report only from systems you control.

## Preview scope

Reports about the current developer preview are welcome, including the mixer, installer, uninstaller, virtual drivers and VBAN handling. There is no guaranteed response time during preview.

Use VBAN only on trusted private networks. Stream names and IP filters do not authenticate a sender. Keep MIDI reception disabled unless needed. Only load trusted Audio Units and presets. Review source before installing system-wide drivers. The preview lacks Developer ID signing and notarization.

# Security policy

## Reporting a vulnerability

Please do not open a public issue for a security problem.

Report it privately through GitHub: open the [Security tab](https://github.com/lokihost/snikt/security) of this repository and choose **Report a vulnerability**. Include the Snikt version, your macOS version, the steps to reproduce the problem and what an attacker could do with it. Do not include real tokens or credentials.

## Supported versions

Only the latest version gets security fixes.

## Areas of particular interest

- Handling of the Claude sign-in token when the direct Claude lookup is turned on (off by default)
- Commands Snikt runs: `usageCommand`, `agy`, `grok` and `/usr/bin/security`
- Changes to the system Dock's settings and how they are restored

What Snikt reads and contacts is listed under [AI usage lookups](README.md#ai-usage-lookups).

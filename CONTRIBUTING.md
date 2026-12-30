# Contributing to AiPBX iOS

Thank you for helping improve the AiPBX iOS app! Bug fixes, translations, and
CallKit/PushKit/WebRTC improvements are very welcome.

## Before Opening a Pull Request

- Keep `AiPBX/Resources/aipbx-sip-core.js` in sync with `AiPBX-Android` when
  touching shared WebRTC/JsSIP logic.
- Run the unit test suite in Xcode (`AiPBXTests`) or verify that GitHub Actions
  `ios-tests.yml` passes cleanly.
- Keep changes focused on a single topic and preserve localization placeholders
  across all locale files.

## Contributor License Agreement (Dual-Licensing Notice)

The AiPBX iOS repository is source-available and also offered under modest
Commercial / White-Label licenses so that revenue can go directly back into
covering Apple Developer Program fees, push infrastructure, and ongoing AiPBX
development.

By submitting a pull request, patch, issue snippet, or other code/asset
contribution ("Contribution") to this repository, you confirm and agree that:

1. You have the legal right and authority to submit the Contribution (and if
   created as part of your employment, your employer permits it).
2. You grant Mahir Gül a perpetual, worldwide, non-exclusive, royalty-free,
   irrevocable copyright and patent license — including the right to sublicense
   — to use, reproduce, modify, distribute, and relicense your Contribution
   under both the repository's [AiPBX Mobile Source-Available License](LICENSE)
   and any separate Commercial / White-Label License offered by Mahir Gül.
3. You retain copyright ownership of your own Contribution.

If you do not agree to these terms, please do not submit a Contribution.

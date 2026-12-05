# PostBud

PostBud is a small Mac app that checks your Danish digital post twice a day (07:47 and 17:47), or as often as every hour, and emails each new letter to you with the documents attached, or saves it to a folder. It reads both places Danish mail arrives:

- e-Boks, for post from companies such as banks, insurers and employers
- Digital Post, for post from public authorities such as your kommune, Skat or Udbetaling Danmark

It can also translate letters from Danish into another language, for free on the Mac or with Claude.

<img src="docs/screenshot.png" width="520" alt="PostBud's settings window: CPR number, e-Boks mobile password, email delivery, free on-device translation into English, and the check schedule">

PostBud is unofficial. It uses the same login and interfaces as the e-Boks mobile app, through the open-source [Net-Eboks](https://github.com/dk/Net-Eboks) tool, so it may stop working if e-Boks, Digital Post or MitID change their login.

Download: [PostBud.zip from the latest release](https://github.com/barbro66/PostBud/releases/latest/download/PostBud.zip). There is also a short page at [barbro66.github.io/PostBud](https://barbro66.github.io/PostBud/).

## What you need

- A Mac with Apple silicon (M1 or later) and macOS 15 or later. Free translation needs macOS 26 or later
- MitID on your phone
- For email delivery, Apple Mail set up on the Mac with an account that can send (see below). If you don't use Apple Mail, choose "Save to a folder" instead
- For translation with Claude (optional), an Anthropic API key with some credit

## Install

1. Unzip and drag PostBud into your Applications folder.
2. The app is not notarised by Apple, so macOS blocks it the first time. Double-click it once and click Done, then go to System Settings > Privacy & Security, scroll down and click "Open Anyway" next to PostBud.

## Email goes through Apple Mail

PostBud has no mail server of its own. To email a letter, it asks Apple Mail on the same Mac to send it, from whichever account Mail uses by default. So for email delivery:

- Mail must be set up with an account that can send, such as iCloud, Gmail, Outlook or your work account. You can add one in Mail under Mail > Add Account.
- The letter is sent from that account, so it also appears in that account's Sent folder.
- Mail opens in the background when a letter is sent, if it isn't open already.
- The first time, macOS asks whether PostBud may control Mail. Click OK. If you clicked Don't Allow, turn it on again in System Settings > Privacy & Security > Automation > PostBud.
- If Mail can't send, for example because the account needs its password again, the letter stays unsent. PostBud tries again at the next check and writes the failure in its log.

If you would rather not involve Mail, choose "Save to a folder". Each letter then goes into its own subfolder and you get a notification.

## Set up

This takes about five minutes.

1. Enter your CPR number and your e-Boks mobile password. This is the password for the e-Boks app, not your MitID. If you don't have one, click "Don't have one? Create it…" and follow the steps.
2. Choose "Email it to me" and enter your address, or "Save to a folder".
3. Click "Log in with MitID" and approve in the MitID app. PostBud is then registered as a device on your e-Boks account (you can see it on e-boks.dk under Menu > Mobiladgang > Aktiverede enheder), and it keeps your Digital Post login on the Mac.
4. Click "Turn on". macOS asks whether PostBud may control Mail: click OK. With email delivery you get a "PostBud is set up" email.

Under "Check" you can choose twice a day, every 6 hours, every 3 hours or every hour.

The first check marks your existing e-Boks post as already seen, and sends Digital Post letters from the last 14 days. After that you only get new letters. The Mac must be logged in for the checks to run; if it is asleep at check time, the check runs when it wakes. The first time a check runs, macOS may ask whether PostBud may use its Keychain items. Enter your Mac password and click "Always Allow".

## Translation

Under "Translate into", choose a language, then choose a translator.

"Apple, on this Mac" is free. Letters are translated on the Mac by Apple's own translation, so they never leave it. Scanned letters are read with macOS text recognition first. It needs macOS 26 or later and covers about 20 languages, including English, German, Ukrainian, Arabic, Polish, Turkish, Spanish and Chinese. The first time, PostBud asks you to download the language. The wording is plainer than Claude's, and tables lose their layout.

"Claude" gives better translations of official wording and covers more languages, such as Somali, Tigrinya, Persian and Urdu. It needs your own Anthropic API key, which is separate from a Claude subscription. Create one at platform.claude.com under Settings > API keys, add a little credit under Settings > Billing, then paste the key into PostBud and click Test. A typical letter costs well under one krone.

Either way you get a translated PDF next to each original, with the subject line translated too. The Danish original remains the authoritative version.

## Privacy

Your CPR number, e-Boks password and API key are stored in the Mac's Keychain. The Digital Post login is stored in `~/Library/Application Support/PostBud/digitalpost.json`, readable only by you; anyone with that file can read your Digital Post. Letters go only to you, and to Anthropic if you translate with Claude. Nothing is sent to the author of PostBud.

Reading Digital Post this way does not mark letters as read on borger.dk or mit.dk.

## Problems

- Click "Check now" to test, and "Open log" to see what happened.
- If the Digital Post login expires, PostBud shows a notification. Click "Connect again" and log in with MitID.
- If the MitID login stops part-way, NemLog-in may be refusing connections for a while. Wait an hour and try again.
- If the login window doesn't start, something else may be using port 9999. Restart the Mac and try again.
- To stop, click "Turn off". To remove PostBud's access completely, also remove the device on e-boks.dk under Menu > Mobiladgang and delete the PostBud folder in `~/Library/Application Support`.

## Building from source

You need Xcode's command-line tools and the Perl modules Net::Eboks needs, installed with local::lib in `~/perl5` (for example `cpanm --local-lib ~/perl5 Net::Eboks`). Then:

```
./build.sh                      # ad-hoc signed
SIGN_ID="Apple Development: …" ./build.sh   # signed with your certificate
```

The app is in `build/PostBud.app`, and `build/PostBud.zip` is ready to share. Signing with a real certificate keeps the Keychain from asking again after each rebuild.

The scheduled check is a launchd agent at `~/Library/LaunchAgents/dk.barbro.postbud.schedule.plist`. `PostBud.app/Contents/MacOS/PostBud --run` runs one check, and `--reschedule` re-registers the agent.

## Credits

The e-Boks and MitID login code comes from [Net-Eboks](https://github.com/dk/Net-Eboks) by Dmitry Karasik, which is bundled in the app under the two-clause FreeBSD licence (see `THIRD-PARTY.md`). The Digital Post interface was worked out with help from [ebox](https://github.com/chime-mu/ebox) and [digitalpost-mcp](https://github.com/kjaerhusm/digitalpost-mcp).

## Licence

PostBud is released under the two-clause BSD licence (see `LICENSE`), the same licence as Net-Eboks.

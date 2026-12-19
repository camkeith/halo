# DRAFT: store edition changes to the Privacy Policy and Terms

**Status: draft for the owner to approve. Not in force, not published and not in any build.** A lawyer should read the Terms part. `docs/legal/privacy.md` and `docs/legal/terms.md` are unchanged and still describe the direct edition, and the store build still bundles them. Do not upload the store edition until approved text replaces them there.

Each item names a passage in the current text and gives its store wording. Everything not listed stays the same.

## Decisions for the owner

1. **Agreement.** The store edition has no Agree step, because App Review guideline 2.4.5(vi) does not allow a license screen at launch. The draft says that using Halo is agreeing. That is weaker than pressing a button, above all for arbitration. The alternative is to leave arbitration out of the store Terms.
2. **License agreement in App Store Connect.** Apple's standard license applies unless a custom one is added there, and a custom one must include Apple's minimum terms. Decide which applies, and whether the PolyForm license and the App Store's rules fit together.
3. **Contacts, in both editions.** The Privacy Policy says "Contacts and Notifications are not in this build. Halo does not ask for them." That is wrong for Contacts: Halo asks for it when someone connects Contacts in Sources. The direct edition's sentence is corrected with its other legal changes at release; the store text must match it.

## Privacy Policy

### Opening, after the first paragraph (new)

> This policy covers Halo from the Mac App Store and TestFlight. Halo downloaded from our website is a separate edition with its own policy. The two keep separate libraries, settings, models and keys, and neither reads the other's.

### Summary, the bullet that starts "Your dictionary, your snippets"

> - Your dictionary, your snippets and the spellings Halo learns stay in the encrypted library on your Mac. This edition does not read text in other apps.

### What Halo stores, Dictionary and snippets

Replace "the text Halo types" with "the text Halo writes".

### What Halo stores, Where it is kept

Replace the sentences about the library's place, the keychain and the agreed version of the terms with:

> Your library, its recovery file and Halo's preferences are inside Halo's own container, a folder macOS keeps for this app in your user Library. Downloaded models are in a second folder that only Halo and its two services share. The library's key, and an Exa API key if you add one, are in your login keychain under names that only this edition uses.

Leave out the last sentence, because this edition does not record which version of the Terms you agreed to.

### Facts Halo reads about your Mac

Replace three bullets and leave out the FileVault one:

> - its current keyboard layout, to find the key that pastes;
> - while your pointer is at the notch, whether a menu is open on screen and whether a window fills the screen, from the positions of windows and never their titles or contents;
> - whether Secure Input is on and your clipboard privacy setting, to check that dictation can work.

Take FileVault and the Globe key out of the lists of codes in the logs and in Copy Report.

### How Halo processes your data, Dictionary and snippets, and Learning

Leave out "and with names on screen" and "and the names on screen". Replace "Halo types the text you saved for it" with "Halo writes the text you saved for it". Replace Learning with:

> **Learning.** With Learn from my corrections on (Settings, Dictation), Halo learns a spelling when you correct a dictation in Dictations. Teach Halo and Add to Halo Dictionary add a word whenever you choose them. Halo never watches you type and never reads your corrections in other apps. Every learned spelling is listed in Settings, Dictionary, Learned, where you can remove it.

### What leaves your Mac, Automatically

Replace the last sentence with:

> Halo itself has no update check, no crash reports and no telemetry. The App Store or TestFlight installs updates, under Apple's terms. If you choose to share crash data with developers, or use a TestFlight beta, Apple may send us crash reports, basic facts about installs and use, and any feedback you submit. Halo adds nothing to them.

### Permissions Halo asks for, Accessibility

Replace the bullet with:

> - **Pasting:** to press Command-V for you after you dictate. macOS lists this permission under Accessibility, or System & App Protection Override, in some versions. Halo uses it only to send that one shortcut. It does not read other apps' windows, fields or text. Without it, Halo puts your words on the clipboard and you paste them yourself.

### Permissions, Context read to Never read

Replace these five passages (Context read, Around the cursor, Names on screen, Learning from your fixes, Never read) with:

> **What Halo knows about other apps.** Halo stores the name of the app you dictated into with each dictation. It does not read the text, fields or window titles of other apps, so it cannot tell whether a paste arrived or what kind of field you are in. While macOS reports Secure Input, which password fields usually turn on, Halo copies your words and does not paste them. It still keeps that dictation in Dictations, like any other, and you can delete it there.

### Permissions, Where Halo appears

Keep the text, and end the second sentence at "to see whether a menu is open or a window fills the screen".

### Permissions, Contacts and Notifications

Replace the bullet "Contacts and Notifications are not in this build. Halo does not ask for them." with:

> - **Contacts:** to read names from the contacts you allow, when you connect Contacts in Sources. Halo asks only then, and keeps what it reads in your library on this Mac.
> - **Notifications** are not in this build. Halo does not ask for them.

### Permissions, Teach Halo

> **Teach Halo.** When you choose Teach Halo (its shortcut or the menu bar item), Halo reads the text on the clipboard once and asks before it adds anything. Add to Halo Dictionary in the Services menu hands Halo the text you selected without reading anything else.

### Permissions, Clipboard, first paragraph

> **Clipboard.** Halo writes by copying and pasting. It puts your words on the clipboard, marked as concealed and transient, so that clipboard managers that honor those marks skip them and Universal Clipboard does not offer them to your other devices. If you allowed pasting, it then sends one Command-V to the app in front. Your words replace what was on the clipboard and stay there until something else is copied. Halo does not read or restore what was there before. If macOS refuses to let Halo put your words on the clipboard, Halo does not paste, tells you so, and keeps the words in memory for Paste Last Transcript.

In the next paragraph, replace "in an app it cannot read; for those two reads" with "; for those two reads".

### Keeping and deleting data

Leave out "What was on your clipboard before Halo typed" and "The text read around the cursor, and names read on screen". Replace the passage on removing everything with:

> To remove everything this edition keeps, choose Delete All Dictations, then Erase Immediately, in Settings › Privacy, quit Halo, and delete the folders macOS keeps for it in your user Library: the ones in Containers named io.github.camkeith.halo, io.github.camkeith.halo.speech and io.github.camkeith.halo.llm, and the one in Group Containers whose name ends in io.github.camkeith.halo. Then delete Halo's items, whose names end in ".appstore", in Keychain Access. Removing the app alone does not delete them. This does not touch a library made by the edition from our website.

## Terms of Service

### Opening, arbitration notice

Replace "within 30 days after you first agree in Halo" with "within 30 days after you first use Halo".

### Agreement and scope, the agreement sentences

Replace "You agree to these terms for Halo when you choose Get Started or Download Later on Halo's welcome screen, or Agree when Halo shows you these terms." with:

> These terms cover Halo from the Mac App Store and TestFlight. Halo links them on its welcome screen and in Settings › About. By using Halo after that, you agree to them. No button in Halo records your agreement.

### Your Mac and your data

Leave out the facts this edition does not read ("how its Globe or Fn key is set" and "whether FileVault is on"). Replace the paragraph's start, up to "sends none of it", with:

> To write your words, Halo puts them on your clipboard, where they replace what was there, and, if you allowed pasting, sends Command-V to the app in front. It cannot confirm that a paste arrived. It does not read text in other apps. It reads your clipboard when you choose Teach Halo, or when a snippet you say contains `{clipboard}`.

In the summary, leave out "and some text in the app you dictate into".

### Updates and changes to the app

Replace "This build does not check for updates, so a new version reaches you only when you choose to install it. There is no update check to turn off." with:

> The App Store or TestFlight installs new versions, as you set it up there. Halo does not check for updates itself.

### Disputes and arbitration, who it covers

> This section applies to you if you use Halo under a version of these terms that includes it, unless you opt out.

### Opting out, Deadline

> - **Deadline.** Within 30 days after the day you first use a version of Halo whose terms include this section.

### Changes to this section, and Changes to these terms

Replace each "agree to" and "agree to them in Halo" that refers to a button with "use". A material change needs a notice in Halo that does not block it. That notice is not built.

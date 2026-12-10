CardKeep for Mac
================

CardKeep keeps your business-card contacts on your own computer. This is the Mac
version: it holds your contacts, lets you import and export them, and syncs with the
CardKeep app on your phone over your home network. It runs on macOS 12 or later, on
Apple silicon and Intel Macs.

Install it
----------
1. Drag CardKeep.app into your Applications folder.
2. The first time, Control-click CardKeep in Applications and choose Open, then Open
   again. macOS asks because this build is not signed by an Apple developer account.
   If it still says CardKeep "cannot be opened" or "is damaged", open Terminal and run
       xattr -dr com.apple.quarantine /Applications/CardKeep.app
   then open it again. After the first time it opens normally.

Read your cards (no phone needed)
---------------------------------
Choose your card photo folder: the button on the empty Contacts list, or + then
"Card photo folder...", or Settings, Card photos. CardKeep reads every card photo in it
with Apple's Vision framework, on this Mac, and keeps reading new ones as they arrive (a
camera folder synced by iCloud Drive, Dropbox and the like works). Clear cards save to
Contacts; the rest wait in Review. CardKeep remembers the folder, so it reads new photos
the next time it opens without asking again.

Update it
---------
Open Settings, then Updates, then "Check for updates". If a newer version is on GitHub,
CardKeep shows what is new and opens the download in your browser. Quit CardKeep, unzip
the download and drag the new CardKeep into Applications, replacing the old one. Do the
Control-click and Open step once more.
Nothing is checked in the background unless you switch on "Check when CardKeep opens".
Only github.com is contacted, and nothing about you is sent.

Your contacts
-------------
Contacts, card photos and backups live in CardKeep's own storage,
~/Library/Containers/com.axialforge.cardkeep, not inside the app, so replacing or
deleting the app never touches them. To move CardKeep to another Mac or PC, use Export
and backup on this one and Restore on the other.

Sync with the phone
-------------------
On the phone open Sync to desktop. On the Mac open Sync with phone and press Scan with
webcam, then hold the phone's code up to the camera; macOS asks once whether CardKeep may
use the camera. Or tap Copy code text on the phone and paste it into the Mac. Keep both on
the same Wi-Fi. The Mac only ever calls the phone, so the firewall needs no change; if
macOS asks whether CardKeep may find devices on your local network, choose Allow.

Sync with your Solid pod (optional)
-----------------------------------
Settings, Solid pod: type your WebID or pick your pod provider and sign in on its page in
your browser. Then use an address book in the pod or make a new private one. CardKeep keeps
contacts, companies, events, tags, follow-ups and notes in step with the pod (card photos
stay here), so several computers can share one library and other Solid apps can read it.
If your address book isn't listed, press "Use another address book..." and paste its address.
Only the pod you chose is contacted, and only while you are signed in. Disconnect forgets
the sign-in on this Mac and leaves your contacts on both sides.

Keys
----
Command-F searches, Command-N adds a contact, Command-S saves, Esc goes back.

Remove it
---------
Quit CardKeep and drag it from Applications to the Trash. Your contacts stay in
~/Library/Containers/com.axialforge.cardkeep until you delete that folder too.

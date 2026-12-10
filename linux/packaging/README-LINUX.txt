CardKeep for Linux
==================

CardKeep keeps your business-card contacts on your own computer. This is the Linux
version: it holds your contacts, lets you import and export them, and syncs with the
CardKeep app on your phone over your home network. It runs on 64-bit Intel/AMD Linux
with GTK 3 (Ubuntu 22.04 or newer, Debian 12, Fedora 38 and the like). No root needed.

Run it
------
1. Unpack the download into a folder of its own, for example
       mkdir -p ~/Apps && tar -xzf CardKeep-<version>-linux-x64.tar.gz -C ~/Apps
2. Start it with ~/Apps/CardKeep/cardkeep
3. To put CardKeep in your application menu, run ~/Apps/CardKeep/install.sh once.
   It only writes to ~/.local/share. Run it again if you move the folder.

Read your cards (no phone needed)
---------------------------------
Choose your card photo folder: the button on the empty Contacts list, or + then
"Card photo folder...", or Settings, Card photos. CardKeep reads every card photo in it
and keeps reading new ones as they arrive, so a phone camera folder synced by Dropbox,
Syncthing or Nextcloud just works. Clear cards save to Contacts; the rest wait in Review.
Reading happens on this computer with the Tesseract that comes with CardKeep; nothing is
sent anywhere. Photos of a card on a desk work well: fill most of the picture with the card,
in good light, and keep it flat.

Update it
---------
Open Settings, then Updates, then "Check for updates". If a newer version is on GitHub,
CardKeep shows what is new and opens the download in your browser. Quit CardKeep and
unpack the new download over the old folder (the same tar command), then run install.sh
again. Nothing is checked in the background unless you switch on "Check when CardKeep
opens". Only github.com is contacted, and nothing about you is sent.

Your contacts
-------------
Contacts, card photos and backups live in ~/.local/share/com.axialforge.cardkeep, not in
the CardKeep folder, so replacing or deleting the program never touches them. To move
CardKeep to another computer, use Export and backup on this one and Restore on the other.

Sync with the phone
-------------------
On the phone open Sync to desktop. On the PC open Sync with phone and press Scan with
webcam, then hold the phone's code up to the camera. Or tap Copy code text on the phone
and paste it into the PC. Keep both on the same Wi-Fi. The PC only ever calls the phone,
so ufw or firewalld need no rule.
If CardKeep says it may not use the camera, add yourself to the video group and log out
and back in:
    sudo usermod -aG video $USER

Sync with your Solid pod (optional)
-----------------------------------
Settings, Solid pod: type your WebID or pick your pod provider and sign in on its page in
your browser. Then use an address book in the pod or make a new private one. CardKeep keeps
contacts, companies, events, tags, follow-ups and notes in step with the pod (card photos
stay here), so several computers can share one library and other Solid apps can read it.
If your address book isn't listed, press "Use another address book..." and paste its address.
Only the pod you chose is contacted, and only while you are signed in. Disconnect forgets
the sign-in on this computer and leaves your contacts on both sides.

Keys
----
Ctrl+F searches, Ctrl+N adds a contact, Ctrl+S saves, Esc goes back.

Remove it
---------
Run ./install.sh --remove from the CardKeep folder, then delete the folder. Your
contacts stay in ~/.local/share/com.axialforge.cardkeep until you delete that too.

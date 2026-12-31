# Ramble 0.80.0 for Windows and Linux

The dictation key works on Ubuntu 26.04 now, and on other Wayland desktops with GNOME 48 or newer.

- **Hold a key on Wayland.** Press **Allow** on Ramble's first page. Your desktop then asks which keys you want to hold, and proposes Ctrl+Super+Space. It also asks whether Ramble may paste for you: turn on **Allow Remote Interaction**, then press **Share**. After that you hold the keys, talk and let go, as everywhere else. Press them twice to talk without holding them.
  - After each dictation, GNOME shows its orange sign for screen sharing for five seconds, because Ramble borrows a keyboard from it to paste. Ramble gets no picture of your screen.
  - The terminals kitty, Alacritty and foot don't take the words: copy them from Ramble's window. With a Russian keyboard layout, GNOME's own terminals don't take them either.
  - KDE Plasma can lend an app keys, too, but we haven't tried Ramble there.
- **The next dictation is no longer cut off.** If you ended a hands-free dictation and held the key again right away, Ramble stopped after a moment. Now it listens until you let go.
- **Too short? Ramble says so.** If you let go before it could hear a word, it said nothing.
- **Names in your dictionary no longer swallow short answers.** With many names, an answer of a second or two could come out empty.
- **German and Portuguese keep their words beside English.** "Er kommt um acht. Thank you." lost "Er" and "um".
- **Web addresses keep their port.** A spoken "localhost colon 3000" stays one address.
- **Clearer words in every window,** in all 26 languages. Voice Lock is now called **Only me**.

Everything happens on your computer. Ramble goes online only to download the speech model.

The packages are not signed, so Windows warns you before it installs them.

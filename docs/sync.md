# How your devices stay the same

Add a second device in Settings, under Your devices (on the Mac, Windows and Linux: Privacy, My devices). From then on both keep one dictionary and one set of numbers. They talk to each other over your own network. There is no server, no account and no internet in between.

Your dictations, recordings and their sound are never part of it.

## What you see

1. Choose **Add a device** on both devices.
2. Choose the other device in the list.
3. Both screens show six digits. If they are the same, choose **Yes, the same** on both.

After that nothing needs to be pressed. When both devices are on the same network and Ramble is running (on a phone: on the screen), a change on one appears on the other a few seconds later. If the two were apart, they catch up the next time they meet. When the same word was changed on both, the later change stays, by the clocks of the two devices.

Add only devices of your own. A device you added can change every word and snippet of your dictionary, and with that what Ramble writes on this one.

**Forget** removes the device (in Settings on the Mac: **Remove** and its name). The words it brought stay in your dictionary, and what you said on it stays counted. Ten minutes later your other devices may hear of it: each one does the next time it meets this one, and forgets the device too. So a lost phone has to be forgotten once, on a device that still meets the others. Look at the list on each of them all the same: a device shares with those it shows, and with nobody else.

A forgotten device cannot come back by itself. It is added again like a new one, with the six digits. It hears nothing about it: it keeps the words it already has, and still shows your devices until you choose Forget there too.

The ten minutes are there for the device you give away. You can forget all others on it, one after another, and they stay together. If you add a device again within that time, the others never hear that it was gone.

Whoever has a lost device, and can open it, can choose Forget on it as well. Your devices would then forget each other, but not the lost one. You would see that in the list, forget it on each device that shows it, and add the others again.

## What is open on the network

- Before you add a device: nothing. Ramble does not listen and does not announce itself.
- While you add a device: Ramble says the name of your computer or phone to the local network, so that you can choose it.
- After that: Ramble announces a random name, new at every start and at the first change after an hour, with a short code for each device you added. Only that device can tell whose code it is. A Mac, an iPhone and an Android phone add the network name that the system gives them, as they do for everything they announce.

Ramble calls and answers only addresses of the local network (`10.x`, `172.16–31.x`, `192.168.x` and `169.254.x`), and this computer itself. A network at work or a VPN may use such addresses too. Whoever calls from there learns nothing without the key of a device you added.

## What is kept

One file, `devices.json`, beside the app's other data: the id of this device, made up when you add the first one, the devices you added with their keys, when each was last met, the dictionary with the time of each change, the daily numbers of each device, and the ids of the devices that were forgotten, with the time. Only you may read it. Phones and the Mac leave it out of backups.

If you copy a whole computer to another one, both have the same keys and are one device in the lists: Forget removes both. Their dictionaries stay the same. Each counts its own dictations as soon as your other devices know more of its days than it does itself. Until then the larger number of a day counts, so what was said on both on the same day is not added up. The same happens on a device that was put back to an older day.

A new phone that was set up from the backup of an old one is a new device, because the file is not in the backup. The dictations it brought are counted once: two counters that begin with the same days, with 100 words or more on them, are the same counter up to the day on which they differ.

## The protocol

The shared part is `core/ramble-sync`. It has no network access, no clock and no source of randomness of its own, so all of it is tested without two devices.

**Finding.** Bonjour (mDNS), service `_ramble-sync._tcp`. The TXT record has `v`, the version, `i`, the random name of this start, `p`, the codes of the known devices, and, only while a device is being added, `n`, its name, and `k`, its kind. A code is the first 4 bytes of HMAC-SHA256 with the key of the pair over `ramble here`, the side of the device in the pair, and `i`.

**Frames.** TCP. Each frame is its length, 4 bytes, most significant first, and then its content. Before the other device is known a frame has at most 2 KB, later at most 8 MB. A frame may take 10 seconds, and the answer of a person 3 minutes. At most eight others are let in at once, and ten in a second. Six of them may be unknown: one more, and the oldest unknown call is closed, so a known device finds a place. Open frames are JSON with `t` for the kind and binary values in Base64. There is one way to write each of them, without spaces and in the order of the table, and a frame that is written in another way ends the call. The transcript is SHA-256 over every open frame, each with its length in front.

**Adding a device.**

| Who | Frame | Holds |
|---|---|---|
| Caller | `pair` | version, its random name, device, promise = SHA-256(`ramble promise` · key · nonce) |
| Listener | `key` | version, device, X25519 key, nonce |
| Caller | `shown` | the X25519 key and the nonce that were promised |

Both sides now have the same X25519 secret. The six digits are the first 8 bytes of SHA-256(`ramble digits` · transcript) as a number, modulo one million. Somebody in the middle has to choose their keys before they see the others, so they have one chance in a million. A caller knows the digits before the listener shows them, and could go away and try again without anybody seeing it. So others may ask five times. Then Ramble says that the connection was lost, until you choose Add a device again.

When you press Connect on both devices at once, each calls the other. Then the call of the device whose random name comes first in the alphabet goes on, and the other call is not answered. While a device calls the one you chose, it answers nobody else who wants to be added.

Each side then sends `match` or `differ`, sealed. After two `match`, both keep the key of the pair, HKDF-SHA256(salt: transcript, secret, `ramble pair`), and their side of it: 1 for the caller, 0 for the listener. Then they share.

**Meeting again.** The caller sends `hello` with a new X25519 key and HMAC(pair key, `ramble hello` · own side · key · random name of the listener). The listener answers `hello` with its own new key and HMAC(pair key, `ramble answer` · own side · caller's key · own key). The side keeps a device from taking its own words for the other's, and the name makes a greeting worthless once the listener has another one. A device that is not known gets no answer. If a known device cannot be reached, Ramble calls again after a minute, then after two, and so on up to about an hour.

**Sealing.** ChaCha20-Poly1305. The keys are HKDF-SHA256 with the transcript as salt, over the X25519 secret followed by the pair key, if there is one, for `ramble caller` and `ramble listener`. The nonce is 4 zero bytes and the number of the frame, 8 bytes, most significant first. Every conversation has new keys, so an old recording of the traffic stays closed even if a device is lost later.

**Sharing.** The caller sends its ledger, the listener joins it and sends the result back. A ledger has one entry for each word: when it was last changed, on which device, and the word itself. A word that was removed leaves only the hash of what was said; whoever has the file can guess a word and compare. Joining takes the later entry, so any order gives the same dictionary. Each device counts its own dictations, day by day. Of two copies of one counter the larger number of each day counts, and the page of numbers adds the devices up.

A ledger also has the devices that were forgotten, by id, each with a time. Joining takes the later time, and nothing takes a device off this list. A device that hears of one it knows ends that pair and deletes the key, and the call, if there is one. When two devices are added, each notes the time that both lists have for the other one: only a later time ends the new pair. A new time is always later than the one before it, by whatever clock. The list takes 200 devices, and beyond that only those that have a counter.

What no Ramble writes is left out: an entry under the name of another word, empty or endless words (1,000 bytes, 20,000 for what a snippet writes), signs that nobody sees except line ends and tabs, times after the year 9999, and numbers that no person reaches. A word like that in your own dictionary stays on the device where it is. A ledger that would not fit in one frame takes nothing more in.

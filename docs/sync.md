# How your devices stay the same

Add a second device in Settings, Dictionary, Your devices. From then on both keep one dictionary and one set of numbers. They talk to each other over your own network. There is no server, no account and no internet in between.

Your dictations, recordings and their sound are never part of it.

## What you see

1. Choose **Add a device** on both devices.
2. Choose the other device in the list.
3. Both screens show six digits. If they are the same, choose **Yes, the same** on both.

After that nothing needs to be pressed. When both devices are on the same network and Ramble is running (on a phone: on the screen), a change on one appears on the other a few seconds later. If the two were apart, they catch up the next time they meet. When the same word was changed on both, the later change stays.

**Forget** removes the device. The words it brought stay in your dictionary, and what you said on it stays counted. The other device still shows this one until you choose Forget there too, but the two no longer talk.

## What is open on the network

- Before you add a device: nothing. Ramble does not listen and does not announce itself.
- While you add a device: Ramble says the name of your computer or phone to the local network, so that you can choose it.
- After that: Ramble announces a random name, new at every start, with a short code for each device you added. Only that device can tell whose code it is.

Ramble calls and answers only addresses of the local network (`10.x`, `172.16–31.x`, `192.168.x` and `169.254.x`).

## The protocol

The shared part is `core/ramble-sync`. It has no network access, no clock and no source of randomness of its own, so all of it is tested without two devices.

**Finding.** Bonjour (mDNS), service `_ramble-sync._tcp`. The TXT record has `v`, the version, `i`, the random name of this start, `p`, the codes of the known devices, and, only while a device is being added, `n`, its name, and `k`, its kind. A code is the first 4 bytes of HMAC-SHA256 with the key of the pair over `ramble here` and `i`.

**Frames.** TCP. Each frame is its length, 4 bytes, most significant first, and then its content. Before the other device is known a frame has at most 2 KB, later at most 8 MB. Open frames are JSON with `t` for the kind and binary values in Base64. The transcript is SHA-256 over every open frame, each with its length in front.

**Adding a device.**

| Who | Frame | Holds |
|---|---|---|
| Caller | `pair` | version, device, promise = SHA-256(`ramble promise` · key · nonce) |
| Listener | `key` | version, device, X25519 key, nonce |
| Caller | `shown` | the X25519 key and the nonce that were promised |

Both sides now have the same X25519 secret. The six digits are the first 8 bytes of SHA-256(`ramble digits` · transcript) as a number, modulo one million. Somebody in the middle has to choose their keys before they see the others, so they have one chance in a million, and each try happens in front of you.

Each side then sends `match` or `differ`, sealed. After two `match`, both keep the key of the pair, HKDF-SHA256(salt: transcript, secret, `ramble pair`), and share.

**Meeting again.** The caller sends `hello` with a new X25519 key and HMAC(pair key, `ramble hello` · key). The listener answers `hello` with its own new key and HMAC(pair key, `ramble answer` · caller's key · own key). A device that is not known gets no answer.

**Sealing.** ChaCha20-Poly1305. The keys are HKDF-SHA256 with the transcript as salt, over the X25519 secret followed by the pair key, if there is one, for `ramble caller` and `ramble listener`. The nonce is 4 zero bytes and the number of the frame, 8 bytes, most significant first. Every conversation has new keys, so an old recording of the traffic stays closed even if a device is lost later.

**Sharing.** The caller sends its ledger, the listener joins it and sends the result back. A ledger has one entry for each word: when it was last changed, on which device, and the word itself. A word that was removed leaves only the hash of what was said. Joining takes the later entry, so any order gives the same dictionary. Each device counts its own dictations, and the page of numbers adds them up.

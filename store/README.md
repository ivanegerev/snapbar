# snapbar store: payment setup

**status: checkout is OFF.** `docs/buy.html` has an empty `PAYMENT_LINK`, so clicking Buy on the site shows the "Checkout isn't open yet. Email me and I'll send you a key." page with the trial instead of redirecting anywhere. and the app hides its Buy button while `LicenseManager.checkoutLive` is `false`, showing "Checkout opens soon. Email me for a key: ivanegerev@icloud.com" instead. that's on purpose: the Stripe account is still a sandbox, and a test-mode Payment Link declines every real card on a page that looks like a real store.

there's one plan now: **SnapBar Pro, $19.99 once**, every 2.x update included. the monthly plan is gone as of 2.0. it never went live, so there are no subscribers to move.

## what's left to take real money

1. **activate Stripe** (only i can do this, it needs identity and bank details): dashboard.stripe.com → *Verify your business*. business type "Individual", website `https://ivanegerev.github.io/snapbar/`.

2. **create one live Payment Link** at $19.99. set *After payment → redirect to*:
   `https://ivanegerev.github.io/snapbar/thanks.html?session_id={CHECKOUT_SESSION_ID}`
   then archive the old monthly price so nothing can sell it.

3. **paste it into `docs/buy.html`** (`PAYMENT_LINK`), commit, push. Pages redeploys on its own. an old `?plan=monthly` link lands on the same page.

4. **deploy the license worker**: `bash store/deploy.sh`. it logs in to Cloudflare through the browser, deploys `worker.js`, sets `LICENSE_SECRET` from `store/.secrets.md` and `LICENSE_SIGNING_KEY` from `store/.secrets-signing-key`, and prompts for a live restricted Stripe key (Checkout Sessions: read). the worker already exists at `https://snapbar-store.ivanegerev08.workers.dev` but it's still the Cloudflare hello-world placeholder until this runs.

5. **point the site at the worker**: set `WORKER_URL` in `docs/thanks.html` to the workers.dev URL. do this *after* step 4, not before. with a `WORKER_URL` set and no `STRIPE_SECRET_KEY` on the worker, every buyer sees "we couldn't verify this purchase".

6. **turn Buy on in the app**: set `LicenseManager.checkoutLive = true` and ship an update. until then the app's Buy button stays hidden and people get the email line.

if step 2 isn't done by release, 2.0 ships with `checkoutLive = false` and the email page. that's fine, it's honest.

## how key delivery works

keys look like `SNAP2-<base64url(id)>.<base64url(signature)>` (about 110 characters, paste-only). `signature` is Ed25519 over `"snapbar-license-v2:" + id`. the app holds only the public key (`LicenseManager.swift`) and checks it offline, so nobody can mint a key from the public source. the private key lives in `store/.secrets-signing-key` (raw 32 bytes, base64, gitignored) and in the login keychain as `snapbar-license-signing-key`. lose both and every new key needs a new keypair plus an app update.

Stripe redirects to `thanks.html?session_id=cs_…`. that page either

- **calls the worker** (`WORKER_URL` set): the worker asks Stripe whether the session is actually paid, and only then returns a key whose id is the first 12 bytes of `HMAC(LICENSE_SECRET, session_id)`. reopening the link shows the same key again; or
- **shows "email me for a key"** (`WORKER_URL` empty, which is today's behaviour): no key is shown, the buyer replies to the Stripe receipt.

Stripe emails the receipt separately, and it doesn't contain the key or the thanks link. the thanks page says so.

to activate, the buyer copies the key, picks **SnapBar Pro…** in the menu, and the Pro window fills the key in from the clipboard. then **Activate**.

### issuing a key by hand

    swift scripts/make-license.swift [count]

it reads the private key from `store/.secrets-signing-key` (or the keychain) and prints signed keys with random ids. email the key alone on its own line.

old `SNAP-XXXXX-XXXXX-XXXXX` checksum keys aren't accepted by *Activate* anymore. the app only keeps honouring one already stored on a mac.

## notes

- every key works in snapbar 2, SNAP2 keys and stored legacy ones. there's one key type and the worker already issues only that.
- keys don't expire and the app never phones home, which is why it's one price, once, instead of a subscription.
- if `LICENSE_SECRET` leaks, rotate it. keys already issued stay valid, since the app checks only the signature. sessions just derive different ids.
- if the signing key leaks, anyone can mint keys. generate a new keypair, put the new public key in `LicenseManager.swift` and ship an update.
- `store/.secrets*` is gitignored. nothing committed in this directory contains a credential.

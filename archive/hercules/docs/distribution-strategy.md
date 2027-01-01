# Distribution & Licensing Strategy

Outline for how Hercules will be built, hosted, sold, and licensed once it leaves the repo.
Captured 2026-09-16; licensing approach revised 2026-11-10. None of it is implemented yet.

## Licensing (decided: source-available, PolyForm Noncommercial)

### Why source-available, not closed

AI agents have made reproducing or reverse-engineering software cheap, so keeping the source closed
is no longer a real moat — if there's a market, a competitor can rebuild the functionality either
way. Publishing the source removes the incentive to duplicate it, and the asset worth owning is the
**license rights**, not the secrecy of the code. A restrictive-but-public license also protects
better than a permissive one: under MIT/Apache a competitor can simply fork and sell; under a
noncommercial license that fork is unlawful. The durable advantages are brand, velocity, community,
and being the canonical source.

### The license

- The repo ships under **[PolyForm Noncommercial 1.0.0](https://polyformproject.org/licenses/noncommercial/1.0.0/)**.
  Free for personal, hobby, study, research, and noncommercial organisations (charities, schools,
  public research, government). Any commercial use — including a developer using it at their day
  job — needs a paid commercial license.
- This is **source-available, not open source**: the Open Source Definition forbids field-of-use
  restrictions. Never market Hercules as "open source"; say "source-available" or "free for
  noncommercial use".
- Why not the alternatives:
  - **AGPL + commercial dual-license**: copyleft only triggers on distribution or network service,
    so a business running Hercules unmodified on its own Macs would owe nothing. Works for
    libraries, not end-user apps.
  - **PolyForm Small Business / size thresholds**: the target customer *is* the individual or small
    team developer; exempting small orgs gives away most of the paying audience.
  - **BSL 1.1**: viable, but its mandatory conversion to open source after ≤4 years isn't needed,
    and PolyForm Noncommercial expresses the intent with no custom text to draft.
  - **FSL, Elastic, SSPL**: aimed at competitors or hosting providers, not at charging users.

### Who pays, and the expectation

The target customer is the individual developer or small team free to choose their own tooling —
low budget, used to free software, and capable of building their own tool if the price is wrong.
The working assumption (founder intuition as the archetypal customer, no data yet) is that they'll
pay **$10–$20** for a native Mac tool that fits how they work, looks good, and works well; much
above that and spending the money on AI credit to build a custom tool becomes the alternative.

Most users will get it free, and that's accepted. The goal is to capture the subset who will pay
for a professional tool they use daily, plus businesses whose legal/IT review requires a license.
Larger-team seat sales aren't expected without marketing effort and are not a priority.

## Commercial licenses

- **Personal commercial license** (the main product): owned by the *person*, valid on any machine
  and at any employer, so a developer can buy it themselves without employer approval. Priced in
  the $10–$20 range; exact price and whether it's one-time or perpetual-plus-a-year-of-updates are
  undecided (perpetual + 1 year of updates, Sketch-style, is the current lean).
- **Team license**: the company is the licensee, buys a block of seats, priced at **roughly double
  the personal price per seat**. Exists so larger organisations have an easy, legitimate way to
  pay — at those companies the obstacle isn't a scanner but procurement or legal finding no way to
  buy. **All other details are deferred until there's an actual inquiry.**

### Enforcement: honour system plus an offline key

The source is public, so any technical gate is a one-line patch away from removal. Enforcement is
legal, not technical, and the key is a **receipt**, not DRM:

- **One build**, full-featured. No free/paid split and no model restriction on a free tier.
- First run asks: *noncommercial use*, or *enter a license key*. Paying should feel like supporting
  the tool, not unlocking it.
- Keys are **offline-verifiable signed license blobs** (signed with our private key; the app holds
  the public key). No registration API, no network activation, no phone-home, no activation
  counting — this audience dislikes them, and "Hercules sends nothing to us" is a selling point for
  any company that does security-review it.

## Hosting & delivery

- **Static site**: handinclaw.com, in its own repo (`handinclaw/handinclaw-website`), served by
  Cloudflare Workers static assets and deployed by Cloudflare's Git integration on push to `main`.
  The download button points at a fixed "latest" URL, so the site needs no change per release.
- **Binary distribution** (decided 2026-11-14): Cloudflare R2 behind `dl.handinclaw.com`. Chosen
  over GitHub Releases because it works while the repo is private, keeps downloads on our own
  domain, and holds per-merge beta builds without cluttering the releases list.
  - Production: `hercules/latest/Hercules.dmg`, plus `hercules/releases/<version>/` per release.
  - Beta: `hercules/beta/Hercules.dmg`, overwritten on every merge to `main`.
- **CI/CD**: GitHub Actions (`beta.yml`, `release.yml`, both calling `publish.yml`) builds, signs,
  and notarizes the app, then uploads the DMG. Release Drafter keeps a draft release whose version
  comes from the `major`/`minor`/`patch`/`maintenance` label on each PR; publishing that draft
  ships production.
- **Updates**: Sparkle, since distribution is outside the Mac App Store.

## Sales channel (decided: direct, not Mac App Store)

Direct sale, primarily because Hercules likely needs broader filesystem/process access than App
Sandbox allows. Worth re-confirming against actual entitlement needs.

- **Merchant of Record**: undecided — Lemon Squeezy, Paddle, or Gumroad, all of which handle global
  VAT/sales tax. With no phone-home, Lemon Squeezy's License Keys API no longer tips the decision.
  Fees are ~5% + $0.50 (Lemon Squeezy/Paddle) or 10% (Gumroad), which is noticeable at $10–$20.
  Paddle is stronger for business invoicing if team sales ever materialise.

## Before going public

- [ ] Add the PolyForm Noncommercial `LICENSE` and a short commercial-license note to the README
- [ ] Confirm every dependency's license permits redistribution under these terms
- [ ] Contributor License Agreement (CLA) before accepting outside contributions — needed to keep
      the right to sell commercial licenses covering contributed code (a DCO is not enough)
- [ ] Trademark/name check: "Hercules" collides with the well-known open-source mainframe emulator

## Open decisions

- [ ] Personal license price ($10–$20) and term: one-time vs perpetual + 1 year of updates
- [ ] Merchant of Record: Lemon Squeezy vs Paddle vs Gumroad
- [ ] Team license details — deferred until an inquiry arrives
- [ ] Whether the Mac App Store becomes a secondary channel later

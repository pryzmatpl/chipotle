/**
 * The evidence tier of a foundry deck result — and the one table that maps
 * every tier vocabulary in this package onto the others.
 *
 * ## Why this module exists
 *
 * Four tier vocabularies already coexist in this package, and they do not
 * agree:
 *
 * | Vocabulary | Values | Where |
 * |---|---|---|
 * | `StageEvidenceTier` | `measured \| modelled \| declared` | `src/pdk/stage-contract.ts` |
 * | `EvidenceStatus` | `measured \| missing \| not_applicable` | `src/scoring/core.ts` |
 * | the claim tier | `measured \| modelled \| derived \| unsupported \| absent` | `src/evidence/claim.ts`, `AGENTS.md` §3 |
 * | the envelope tier | `measured \| modelled \| derived \| absent` | the plan's four-value vocabulary |
 *
 * "The same evidence tier" is unenforceable across four vocabularies without
 * one table, and this module is that table.
 *
 * ## The tier this module adds
 *
 * The four vocabularies above all answer **"how strong is this claim?"**.
 * None of them answers **"WHO checked?"** — and for a foundry deck that is
 * the question that matters:
 *
 * - **PhotonIP's transcription** of the foundry's rules is a *derived* claim.
 *   PhotonIP re-typed the foundry's rules into its own checker, so a green
 *   transcription check says "our reading of their rules found nothing".
 * - **The foundry's own deck**, run in the foundry's own tool, is a
 *   *measured* claim about the foundry's rules. It is not a stronger
 *   transcription; it is a different kind of evidence.
 *
 * Those two numbers must never be added, averaged, or reported as one
 * "DRC result". So the deck outcome carries its own tier:
 *
 * ```
 * "foundry-deck"  — the provider's own rules, run in the provider's own tool
 * "transcription" — PhotonIP's reading of a transcription of those rules
 * "absent"        — the check did not run; the artefact states what is missing
 * ```
 *
 * ## The rule the tier obeys
 *
 * `AGENTS.md` §3: *"When you write a report or a summary, carry the tier with
 * the number. A table of 'results' without tiers is a lie by aggregation."*
 *
 * So no deck number appears in an artefact without its tier, and the
 * `decks.json` schema keeps them in the same object for that reason.
 */

import type { StageGateOutcome } from "../pdk/stage-contract.js";

/**
 * The tier of a deck result.
 *
 * - `foundry-deck` — the provider's own rules, run in the provider's own tool.
 *   This is the foundry's verdict.
 * - `transcription` — PhotonIP's own checker reading a *transcription* of the
 *   foundry's rules. This is PhotonIP's verdict, and it is weaker: the
 *   transcription does not implement every rule family the foundry ships.
 * - `absent` — the check did not run. The artefact states what is missing.
 */
export type DeckEvidenceTier = "foundry-deck" | "transcription" | "absent";

/**
 * The tier of PhotonIP's own *client* deck run in KLayout.
 *
 * ## Why this is a separate literal and not a member of `DeckEvidenceTier`
 *
 * `DeckEvidenceTier` is the vocabulary of the foundry-deck runner and the
 * `drc-report.json` transcription (`tiers.ts:63`). Widening THAT union would
 * let a `decks.json` result carry `transcription`, which `deckEvidenceTier()`
 * deliberately cannot produce. So the client deck's tier is its own closed
 * literal, owned by `drc-client.json` alone:
 *
 * - `decks.json` never carries `client-transcription`;
 * - `drc-client.json` never carries `foundry-deck`.
 *
 * It is PhotonIP's own re-typing of the foundry's rules, executed in the
 * same tool the foundry's own deck runs in — so it lands in the envelope as
 * `derived`, never `measured`.
 */
export type ClientDeckTier = "client-transcription";

/** The one literal of the client-deck tier. */
export function clientTranscriptionTier(): ClientDeckTier {
  return "client-transcription";
}

/**
 * The gate vocabulary a deck result joins.
 *
 * Re-exported from `src/pdk/stage-contract.ts` rather than redeclared: a
 * second declaration of the four values is a second vocabulary, which is the
 * thing this module exists to prevent.
 */
export type { StageGateOutcome };

/**
 * The engine that produced a deck result.
 *
 * A foundry-deck result is **not a function of the geometry alone** — it is a
 * function of *(geometry, rule set, engine version)*. The third input is the
 * one that is easiest to lose and the one that changes the answer: the same
 * CEZAMAT SiN160 geometry and the same foundry macro give **16** violations
 * under KLayout 0.29.10 and **24** under KLayout 0.30.14, because 0.30.x
 * reports the foundry's `separation` rule family and 0.29.10 does not.
 *
 * A number without its engine is not reproducible, and a committed number
 * whose engine no longer matches the product's is a stale number presented
 * as fresh.
 */
export interface DeckEngine {
  /** The tool that ran the rules, e.g. `"klayout"`. */
  readonly name: string;
  /** The tool's own version, e.g. `"0.30.14"`. */
  readonly version: string;
}

/**
 * The tier a deck result carries, given what actually happened.
 *
 * The rule is mechanical, so it cannot be forgotten at a call site:
 *
 * - the deck **ran** → `foundry-deck` (the provider's own rules ran);
 * - the deck **did not run** → `absent` (there is no evidence of any tier).
 *
 * There is no path to `transcription` here, and that is deliberate: a
 * *transcription* result is produced by a different command
 * (`photonip signoff drc`, which writes `drc-report.json`), not by the deck
 * runner. The deck runner runs the FOUNDRY's rules or it runs nothing. The
 * tier exists on the transcription's artefact too, and
 * `transcriptionTier()` is the single place that assigns it.
 */
export function deckEvidenceTier(ran: boolean): DeckEvidenceTier {
  return ran ? "foundry-deck" : "absent";
}

/**
 * The tier of PhotonIP's own transcription of a foundry's rules.
 *
 * A transcription is a **derived** reading of the foundry's rules — PhotonIP
 * re-typed them — so it never claims the `measured` strength that a foundry
 * deck carries, and it never claims `foundry-deck`.
 */
export function transcriptionTier(): DeckEvidenceTier {
  return "transcription";
}

/**
 * The gate a deck result earns.
 *
 * - `pass` — the deck ran and found nothing;
 * - `fail` — the deck ran and found violations;
 * - `inconclusive` — the deck did not run and the reason is not a stated
 *   fact about the provider;
 * - `not_applicable` — the deck did not run because the provider states it
 *   does not ship that deck.
 *
 * `inconclusive` never advances a stage (`src/pdk/stage-contract.ts`: *"the
 * agent proposes; the deterministic engine disposes… `inconclusive` never
 * advances a stage. Absence of evidence is never a pass."*).
 */
export function deckStageGate(input: {
  /** Whether the deck ran. */
  readonly ran: boolean;
  /** How many violations the deck reported. */
  readonly violations?: number;
  /** Whether the provider states it does not ship this deck. */
  readonly absentByProvider?: boolean;
}): StageGateOutcome {
  if (!input.ran) {
    return input.absentByProvider ? "not_applicable" : "inconclusive";
  }
  return (input.violations ?? 0) === 0 ? "pass" : "fail";
}

/**
 * The envelope's four-value tier vocabulary.
 *
 * Declared on its own, BEFORE the mapping that uses it, so the mapping can be
 * typed against it without referring to itself. (A `satisfies` clause that
 * reads `typeof TIER_MAPPING` inside `TIER_MAPPING`'s own initializer makes
 * the constant's type circular, and TypeScript then infers `any`.)
 */
export const ENVELOPE_TIERS = ["measured", "modelled", "derived", "absent"] as const;

/** One envelope tier. */
export type EnvelopeTier = (typeof ENVELOPE_TIERS)[number];

/**
 * The envelope's gate vocabulary.
 *
 * ## Why this is declared HERE and not in its consumers
 *
 * The gate vocabulary was specified by the consumers for a long time before
 * it was written down: `gates.ts` mapped certificate statuses, QoI
 * outcomes, deck statuses, booleans and density reports onto the four
 * values below, and `report.ts` called `isEnvelopeGate()` / `isEnvelopeTier()`
 * as type guards - but `tiers.ts` exported neither the type nor the guards,
 * so the package did not compile. A vocabulary that exists only as string
 * literals in the places that use it is a vocabulary nobody can check.
 *
 * So it is declared here, next to `ENVELOPE_TIERS`, and the two vocabularies
 * that coexist in this package are written down side by side.
 *
 * The four values are exactly the ones the consumers already used:
 *
 * | gate | meaning |
 * |---|---|
 * | `pass` | the check ran and the bound holds |
 * | `fail` | the check ran and the bound does not hold |
 * | `inconclusive` | the check could not establish the bound - **never** a pass |
 * | `not_applicable` | the rule set did not decide this design |
 *
 * `inconclusive` is not a soft `fail`: `src/pdk/stage-contract.ts` says
 * *"inconclusive never advances a stage. Absence of evidence is never a
 * pass."*
 */
export const ENVELOPE_GATES = ["pass", "fail", "inconclusive", "not_applicable"] as const;

/** One envelope gate. */
export type EnvelopeGate = (typeof ENVELOPE_GATES)[number];

/**
 * Is this value one of the envelope's gates?
 *
 * A type guard rather than a cast, so `report.ts` can reject an unknown
 * gate at construction instead of carrying it into a report.
 */
export function isEnvelopeGate(value: unknown): value is EnvelopeGate {
  return typeof value === "string" && (ENVELOPE_GATES as readonly string[]).includes(value);
}

/**
 * Is this value one of the envelope's tiers?
 *
 * The tier guard `report.ts` already called, beside the gate guard above -
 * the two are used together to validate a report's vocabulary.
 */
export function isEnvelopeTier(value: unknown): value is EnvelopeTier {
  return typeof value === "string" && (ENVELOPE_TIERS as readonly string[]).includes(value);
}

/**
 * The stage gate a deck result earns.
 *
 * ## Why this is not `deckGate`
 *
 * `evidence/gates.ts` also exports a `deckGate`, and it is a DIFFERENT
 * function: it maps a deck's *status* onto the envelope gate
 * (`"ran" | "not_run"` -> `EnvelopeGate`), while this one maps a deck's
 * *result* onto the stage-contract outcome (`{ran, violations,
 * absentByProvider}` -> `StageGateOutcome`).
 *
 * Both were called `deckGate`, and `index.ts` re-exported both modules, so
 * the package's own public surface had an ambiguous name in it (TS2308).
 * Two functions with one name in one public surface is a collision waiting
 * to resolve to the wrong one, so they are named apart:
 *
 * - `deckStageGate` (here) - the stage-contract outcome;
 * - `deckGate` (gates.ts) - the envelope gate.
 *
 * `deckGate` stays as the name for the envelope gate, because that is the
 * one the envelope vocabulary belongs to, and because the root package
 * already imports it under that name.
 */
export const deckGate = deckStageGate;

/**
 * The earlier name for `deckStageGate`.
 *
 * The deck CLI and `tests/foundry-deck-tier.test.ts` were written against this
 * name while the envelope fix renamed the stage-level function to
 * `deckStageGate`. They are the same function and return the same
 * `StageGateOutcome`; keep the alias so both spellings compile until every
 * caller is migrated.
 */
export const deckOutcomeGate = deckStageGate;

/**
 * The exit code a set of deck results earns.
 *
 * ## Why this is not `outcome.ok`
 *
 * `DecksOutcome.ok` means *"every deck ran"*. It was, until this unit, the
 * process exit code — so a run in which the foundry's own deck reported **24
 * violations** exited **0** and read as success to every script that checks
 * `$?`, and to every human who reads "ran" beside a number as good news.
 *
 * ## The rule
 *
 * - every deck `pass` → **0**
 * - any deck `fail` → **1** (the foundry's own rules found something)
 * - any deck `inconclusive` → **1** (absence of evidence is never a pass)
 * - `not_applicable` → **0** (a stated fact about the foundry, not a fault)
 *
 * `inconclusive` is deliberately non-zero: `src/pdk/stage-contract.ts` says
 * *"`inconclusive` never advances a stage. Absence of evidence is never a
 * pass."* A deck that did not run has proved nothing, and an exit code of 0
 * would tell a pipeline otherwise.
 */
export function decksExitCode(
  decks: ReadonlyArray<{ readonly gate: StageGateOutcome }>,
): 0 | 1 {
  return decks.every((deck) => deck.gate === "pass" || deck.gate === "not_applicable") ? 0 : 1;
}

/**
 * The mapping between the tier vocabularies that coexist in this package.
 *
 * Written down once, so "the same evidence tier" is a fact rather than a
 * hope. The package-internal vocabularies are **left alone** — changing them
 * would touch the scoring and claim machinery, which is out of scope — and
 * the envelope tier is the one every report uses.
 */
export const TIER_MAPPING = {
  /** The envelope's four-value vocabulary. */
  envelope: ENVELOPE_TIERS,
  /** How each package-internal tier lands in the envelope's vocabulary. */
  fromStageContract: {
    measured: "measured",
    modelled: "modelled",
    declared: "derived",
  } as const satisfies Record<string, EnvelopeTier>,
  fromScoring: {
    measured: "measured",
    missing: "absent",
    not_applicable: "absent",
  } as const satisfies Record<string, EnvelopeTier>,
  fromClaim: {
    measured: "measured",
    modelled: "modelled",
    derived: "derived",
    unsupported: "absent",
    absent: "absent",
  } as const satisfies Record<string, EnvelopeTier>,
  /**
   * The deck tiers, mapped onto the envelope.
   *
   * `foundry-deck` is `measured`: a real tool ran the provider's own rules.
   * `transcription` is `derived`: PhotonIP re-typed the rules, so it is a
   * reading of them and not the provider's own verdict. `absent` is `absent`.
   */
  fromDeck: {
    "foundry-deck": "measured",
    transcription: "derived",
    absent: "absent",
  } as const satisfies Record<string, EnvelopeTier>,
  /**
   * The client-deck tier, mapped onto the envelope.
   *
   * A separate table from `fromDeck`, because `client-transcription` is NOT a
   * `DeckEvidenceTier`: it is the tier of `drc-client.json` and must never be
   * produced by the foundry-deck runner. It lands in `derived` — PhotonIP
   * re-typed the rules, so it is a reading of them, not the provider's
   * verdict.
   */
  fromClientDeck: {
    "client-transcription": "derived",
  } as const satisfies Record<string, EnvelopeTier>,
};

/** The envelope tier a deck tier maps onto. */
export function envelopeTierOf(tier: DeckEvidenceTier): EnvelopeTier {
  return TIER_MAPPING.fromDeck[tier];
}

/**
 * The tier vocabularies this table maps from, as one closed union.
 *
 * Every source vocabulary is named here, so a new one cannot be introduced
 * without the table noticing.
 *
 * ## Why `declared` and the deck tiers are in here
 *
 * `declared` is a stage contract's own bookkeeping statement, not a
 * measurement, so it maps to `derived`. The two deck tiers are the ones this
 * module exists for: the foundry's own deck ran (`foundry-deck` ->
 * `measured`), and PhotonIP's transcription of that deck is a derived
 * reading of the rules (`transcription` -> `derived`).
 */
export type SourceTier =
  | EnvelopeTier
  | "declared"
  | "missing"
  | "not_applicable"
  | "unsupported"
  | DeckEvidenceTier
  | ClientDeckTier;

/**
 * The mapping from every known source tier onto the envelope's tier.
 *
 * Written down once, so "the same evidence tier" is a fact rather than a
 * hope.
 */
const TIER_MAP: Readonly<Record<SourceTier, EnvelopeTier>> = {
  measured: "measured",
  modelled: "modelled",
  derived: "derived",
  absent: "absent",
  // A stage contract's own claim is a bookkeeping statement, not a
  // measurement.
  declared: "derived",
  // The quantity does not exist.
  missing: "absent",
  not_applicable: "absent",
  unsupported: "absent",
  // The deck tiers: the foundry's own deck ran (measured); PhotonIP's
  // transcription of it is a derived reading.
  "foundry-deck": "measured",
  transcription: "derived",
  // The client-deck tier: PhotonIP's own transcription run in KLayout. It is
  // not the foundry's verdict, so it is derived and never measured.
  "client-transcription": "derived",
};

/** The envelope tier the client-deck tier maps onto. */
export function clientDeckEnvelopeTier(tier: ClientDeckTier): EnvelopeTier {
  return TIER_MAPPING.fromClientDeck[tier];
}

/**
 * The envelope tier for an arbitrary tier string.
 *
 * ## Why this exists
 *
 * The root package's photonip tool calls `toEnvelopeTier(...)` on a solver
 * result's own tier, and the symbol was never exported - so the root
 * package did not compile against the package it depends on. The tier a
 * solver reports is a *string*, not one of this package's internal
 * vocabularies, so it cannot be mapped with `envelopeTierOf` (which takes
 * a `DeckEvidenceTier`).
 *
 * An unrecognised tier maps to `absent`: the tool must not promote a tier
 * it cannot name into `measured`, and `absent` is the envelope's own word
 * for "nothing was established here".
 *
 * ## Why this uses the table and not `isEnvelopeTier`
 *
 * `isEnvelopeTier(tier) ? tier : "absent"` answers a DIFFERENT question - it
 * asks whether the string is already an envelope tier. A tier that is not
 * yet one (`declared`, `foundry-deck`, `transcription`) has a place in the
 * envelope's vocabulary, and the table is what says where. Using the
 * identity map made every source-only tier collapse to `absent`, which
 * silently demoted the foundry's own deck - the tier this module exists to
 * carry - to "nothing was established here".
 */
export function toEnvelopeTier(tier: string | undefined): EnvelopeTier {
  if (tier === undefined) {
    return "absent";
  }
  return TIER_MAP[tier as SourceTier] ?? "absent";
}

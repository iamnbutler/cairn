// bun test tools/map: the evidence model's readings on small, hand-made inputs.
import { expect, test } from "bun:test";
import { counts, evaluate, gaps, type Claim, type Inputs } from "./evidence";

const claim = (id: number, kind: Claim["kind"], theorems: string[] = [], extra: Partial<Claim> = {}): Claim => ({
	id,
	ref: `^${id}`,
	kind,
	title: `claim ${id}`,
	does: "does",
	sees: "",
	place: null,
	retired: null,
	module: "Examples.T",
	decl: `Examples.T.c${id}`,
	statement: "h",
	triggers: kind === "move" ? ["press"] : [],
	keyed: false,
	witness: null,
	pos: { file: "lean/Examples/T.lean", line: id },
	evidence: theorems.map((t) => ({ role: "sound", theorem: t })),
	...extra,
});
const inputs = (claims: Claim[], extra: Partial<Inputs> = {}): Inputs => ({
	app: "T",
	claims,
	audit: { theorems: { good: { ok: true, extraAxioms: [] }, bad: { ok: false, extraAxioms: ["sorryAx"] } } },
	lock: claims.map((c) => ({ id: c.id, kind: c.kind, status: "active", statement: "h", title: c.title })),
	fuzz: null,
	trusted: null,
	conformance: null,
	capture: null,
	...extra,
});

test("a proved invariant reads as proved, with its gaps listed", () => {
	const [r] = evaluate(inputs([claim(1, "invariant", ["good"])]));
	expect(r!.headline).toBe("proved");
	expect(r!.marks.map((m) => `${m.kind}:${m.state}`)).toEqual(["proved:pass", "fuzzed:gap", "tested:gap"]);
	expect(gaps([r!]).map((g) => g.what)).toEqual(["not fuzzed", "not tested"]);
});

test("every kind of evidence shows, and the strongest names the reading", () => {
	const fuzz = { seed: 0, iterations: 1000, stepsRun: 1, claims: { "^1": { pass: true, sequences: 1000, steps: 50 } } };
	const conformance = { runs: 10, claims: { "^1": { pass: true, runs: 812 } } };
	const [r] = evaluate(inputs([claim(1, "move", ["good"])], { fuzz, conformance }));
	expect(r!.headline).toBe("proved");
	expect(r!.marks.map((m) => m.label)).toEqual(["proved", "fuzzed 1k", "tested 812", "not seen"]);
	const [s] = evaluate(inputs([claim(1, "move", [])], { fuzz, conformance }));
	expect(s!.headline).toBe("broken"); // a move that names no theorem
});

test("a failure anywhere makes the claim broken", () => {
	const fuzz = { seed: 0, iterations: 5, stepsRun: 1, claims: { "^1": { pass: false, failure: { check: "presence", seed: 3, step: 4, message: "gone" } } } };
	expect(evaluate(inputs([claim(1, "move", ["good"])], { fuzz }))[0]!.headline).toBe("broken");
	expect(evaluate(inputs([claim(1, "move", ["bad"])]))[0]!.headline).toBe("broken");
	expect(evaluate(inputs([claim(1, "move", ["missing"])]))[0]!.headline).toBe("broken");
});

test("assumptions read as assumed, and trusted-base fuzzing adds a chip", () => {
	expect(evaluate(inputs([claim(7, "assume")]))[0]!.marks.map((m) => `${m.label}:${m.state}`)).toEqual(["assumed:pass", "unchecked:gap"]);
	const check = (pass: boolean | null, cases = 20000) => ({ suite: "frame", claims: ["^7"], cases, pass, failures: pass === false ? [{ case: 17, seed: "0", message: "differs" }] : [] });
	const [r] = evaluate(inputs([claim(7, "assume")], { trusted: { seed: "0", checks: { "frame.decode": check(true) } } }));
	expect(r!.headline).toBe("assumed");
	expect(r!.marks.map((m) => m.label)).toEqual(["assumed", "fuzzed 20k"]);
	const [a] = evaluate(inputs([claim(7, "assume")], { trusted: { checks: { "frame.decode": check(true), "frame.other": check(false) } } }));
	expect(a!.headline).toBe("broken");
	expect(a!.marks[1]!.detail).toContain("--replay frame --case 17");
	const [b] = evaluate(inputs([claim(8, "assume")], { trusted: { checks: { "frame.decode": check(true) } } }));
	expect(b!.marks[1]!.state).toBe("gap"); // no check names ^8
	const [c] = evaluate(inputs([claim(7, "assume")], { trusted: { checks: { "frame.decode": check(null, 0) } } }));
	expect(c!.marks[1]!.state).toBe("gap"); // ran no cases
});

test("passing memory and stub checks leave a gap when every case skipped the login Keychain", () => {
	const check = { claims: ["^972"], cases: 4, pass: true, evidence: "held in 4 cases", counters: { "liveSkipped:CAIRN_FUZZ_KEYCHAIN unset": 4 } };
	const rows = evaluate(inputs([claim(972, "assume")], { trusted: { checks: { "effects.secret.keychain": check } } }));
	expect(rows[0]!.marks[1]).toEqual({
		kind: "fuzzed", state: "gap", label: "live Keychain skipped",
		detail: "The in-memory store and stubbed HTTP checks passed. Every case skipped the live login Keychain.",
	});
	expect(rows[0]!.headline).toBe("assumed");
	expect(gaps(rows).map((g) => g.broken)).toEqual([false]);
	expect(counts(rows).kinds.find((k) => k.kind === "fuzzed")!.have).toBe(0);
	expect(check.pass).toBe(true);
	expect(check.evidence).toBe("held in 4 cases");
});

test("a Keychain check failure still breaks the claim when live access was skipped", () => {
	const check = { claims: ["^972"], cases: 4, pass: false, counters: { "liveSkipped:CI": 4 }, failures: [{ case: 2, seed: "0", message: "memory read differed" }] };
	const [row] = evaluate(inputs([claim(972, "assume")], { trusted: { checks: { "effects.secret.keychain": check } } }));
	expect(row!.headline).toBe("broken");
	expect(row!.marks[1]!.state).toBe("fail");
	expect(row!.marks[1]!.detail).toContain("memory read differed");
});

test("only a fully skipped Keychain check loses live evidence, across skip reasons", () => {
	const checks = {
		"effects.secret.keychain": { claims: ["^972"], cases: 4, pass: true, counters: { "liveSkipped:CI": 2, "liveSkipped:CAIRN_FUZZ_KEYCHAIN=0": 2, "memory.read": 7 } },
		"effects.http.capture": { claims: ["^973"], cases: 4, pass: true, counters: { "liveSkipped:CI": 4 } },
	};
	const claims = [claim(972, "assume"), claim(973, "assume")];
	const rows = evaluate(inputs(claims, { trusted: { checks } }));
	expect(rows.map((r) => r.marks[1]!.state)).toEqual(["gap", "pass"]);
	const live = { claims: ["^972"], cases: 4, pass: true, counters: { "keychain.concurrent": 1, "keychain.read": 3 } };
	for (const check of [live, { ...live, counters: { ...live.counters, "liveSkipped:CI": 1 } }]) {
		const [row] = evaluate(inputs(claims, { trusted: { checks: { ...checks, "effects.secret.keychain": check } } }));
		expect(row!.marks[1]!.state).toBe("pass");
		expect(row!.marks[1]!.label).toBe("fuzzed 4");
	}
});

test("retired claims have no evidence and no gaps; a changed meaning is a finding", () => {
	const rows = evaluate(inputs([claim(1, "invariant", ["good"], { retired: "gone", statement: "-" }), claim(2, "move", ["good"], { statement: "other" })]));
	expect(rows[0]!.findings).toEqual([]);
	expect(rows[0]!.marks).toEqual([]);
	expect(rows[0]!.headline).toBe("retired");
	expect(gaps(rows).filter((g) => g.row.claim.id === 1)).toEqual([]);
	expect(rows[1]!.ledger).toBe("active, meaning changed");
	expect(counts(rows).live).toBe(1);
});

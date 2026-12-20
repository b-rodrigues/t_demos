-- Demo: Node-level contracts and verification.
--
-- This pipeline shows how declarative contracts follow data between nodes:
--   1. `raw` reads a CSV and declares its output shape.
--   2. `clean` (R) checks the upstream artifact before running and declares its
--      own output shape plus a row-count invariant.
--   3. `py_scored` (Python) checks `clean`, adds a numeric `score` column, and
--      preserves the row count from `clean`.
--   4. `jl_summary` (Julia) checks `py_scored`, aggregates by `group`, and
--      declares a keys-subset invariant against `py_scored`.
--   5. `flagged` (R) declares a deliberately too-narrow contract with policy
--      "warn" to show a non-blocking ContractWarning sidecar.
--
-- Run static checks first:
--   t check --schema src/pipeline.t
-- Then build and inspect evidence:
--   t run src/pipeline.t

raw_contract = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"])
  ],
  name = "raw_people",
  policy = "strict"
)

clean_schema = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    band: col("string", na_allowed = false, in_set = ["low", "mid", "high"])
  ],
  name = "clean_schema",
  policy = "strict"
)

-- Relational invariants belong on out_contract, never in_contract.
clean_contract = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    band: col("string", na_allowed = false, in_set = ["low", "mid", "high"])
  ],
  invariants = [
    row_count_preserved(from = raw)
  ],
  name = "clean_people",
  policy = "strict"
)

py_scored_schema = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    band: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    score: col("double", na_allowed = false, min = 0.0)
  ],
  name = "py_scored_schema",
  policy = "strict"
)

py_scored_contract = contract(
  columns = [
    id: col("int", na_allowed = false, min = 1, unique = true),
    age: col("int", na_allowed = false, min = 0, max = 120),
    income: col("double", na_allowed = false, min = 0.0),
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    band: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    score: col("double", na_allowed = false, min = 0.0)
  ],
  invariants = [
    row_count_preserved(from = clean)
  ],
  name = "py_scored",
  policy = "strict"
)

summary_contract = contract(
  columns = [
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    n: col("int", na_allowed = false, min = 1),
    avg_score: col("double", na_allowed = false, min = 0.0)
  ],
  invariants = [
    keys_subset_of(from = py_scored, col = "group")
  ],
  name = "score_summary",
  policy = "strict"
)

soft_contract = contract(
  columns = [
    age: col("int", na_allowed = false, min = 100)
  ],
  name = "soft_age_guard",
  policy = "soft"
)

flagged_contract = contract(
  columns = [
    tier: col("string", na_allowed = false, in_set = ["adult"])
  ],
  name = "flagged_warn",
  policy = "warn"
)

p = pipeline {
  raw = node(
    command = read_csv("data/people.csv"),
    serializer = ^csv,
    out_contract = raw_contract
  )

  clean = rn(
    command = <{
      clean <- raw
      clean$band <- ifelse(clean$income > 65000, "high",
                     ifelse(clean$income > 45000, "mid", "low"))
      clean
    }>,
    deps = [raw],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [raw: raw_contract],
    out_contract = clean_contract
  )

  py_scored = pyn(
    command = <{
clean.assign(score=(clean["income"] / 1000.0).round(2))
    }>,
    deps = [clean],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [clean: clean_schema],
    out_contract = py_scored_contract
  )

  jl_summary = jln(
    command = <{
using DataFrames, Statistics
combine(groupby(py_scored, :group), nrow => :n, :score => mean => :avg_score)
    }>,
    deps = [py_scored],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [py_scored: py_scored_schema],
    out_contract = summary_contract
  )

  soft_fail = node(
    command = clean |> select($id, $age),
    deps = [clean],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [clean: clean_schema],
    out_contract = soft_contract
  )

  soft_recover = node(
    command = soft_fail ?|> \(x) if (is_error(x)) {
      str_join(["recovered: ", error_code(x)], sep = "")
    } else {
      "unexpected"
    },
    deps = [soft_fail],
    deserializer = ^csv,
    serializer = ^json
  )

  flagged = rn(
    command = <{
      flagged <- clean
      flagged$tier <- ifelse(flagged$age >= 40, "senior", "adult")
      flagged
    }>,
    deps = [clean],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [clean: clean_schema],
    out_contract = flagged_contract
  )
}

print("Building node_contracts_t ...")
res = populate_pipeline(p, build = true, verbose = 1)

-- In check mode (t check), populate_pipeline returns a string and skips the
-- build. Only run build-time assertions when the pipeline actually built.
built = !is_error(res) && type(res) != "String"

if (built) {
  pipeline_copy()

  -- Strict contracts pass across R -> Python -> Julia and evidence is attached.
  check(expect_equal(contract_check(read_node(p.clean), clean_contract).status, "pass"))
  check(expect_equal(contract_check(read_node(p.py_scored), py_scored_contract).status, "pass"))
  check(expect_equal(contract_check(read_node(p.jl_summary), summary_contract).status, "pass"))
  check(expect_equal(nrow(read_node(p.clean)), 10))
  check(expect_equal(nrow(read_node(p.py_scored)), 10))
  check(expect_equal(nrow(read_node(p.jl_summary)), 3))

  ev_clean = explain(p.clean).contract_evidence
  check(expect_equal(ev_clean.output.verification.status, "pass"))
  check(expect_equal(ev_clean.output.verification.authority, "t_verified"))

  ev_py = explain(p.py_scored).contract_evidence
  check(expect_equal(ev_py.output.verification.status, "pass"))
  check(expect_equal(ev_py.output.verification.authority, "t_verified"))

  ev_jl = explain(p.jl_summary).contract_evidence
  check(expect_equal(ev_jl.output.verification.status, "pass"))
  check(expect_equal(ev_jl.output.verification.authority, "t_verified"))

  -- The soft policy records a failed verification, writes a VError artifact,
  -- and lets the downstream node recover from it.
  ev_soft = explain(p.soft_fail).contract_evidence
  check(expect_equal(ev_soft.policy, "soft"))
  check(expect_equal(ev_soft.output.verification.status, "fail"))
  check(is_error(read_node(p.soft_fail)))
  check(expect_equal(read_node(p.soft_recover), "recovered: AssertionError"))

  -- The warn policy records a failed verification without stopping the build.
  ev_flagged = explain(p.flagged).contract_evidence
  check(expect_equal(ev_flagged.policy, "warn"))
  check(expect_equal(ev_flagged.output.verification.status, "fail"))
  check(expect_equal(nrow(read_node(p.flagged)), 10))

  print("✓ node_contracts_t: contract checks and evidence verified")
} else if (is_error(res)) {
  print("[ERROR]", error_message(res))
  exit(1)
}

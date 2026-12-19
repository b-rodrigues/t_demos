-- Demo: Node-level contracts and verification.
--
-- This pipeline shows how declarative contracts follow data between nodes:
--   1. `raw` reads a CSV and declares its output shape.
--   2. `clean` checks the upstream artifact before running and declares its
--      own output shape plus a row-count invariant.
--   3. `summary_stats` checks the clean artifact, aggregates by group, and
--      declares a keys-subset invariant against `clean`.
--   4. `flagged` declares a deliberately too-narrow contract with policy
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

summary_contract = contract(
  columns = [
    group: col("string", na_allowed = false, in_set = ["low", "mid", "high"]),
    n: col("int", na_allowed = false, min = 1),
    avg_income: col("double", na_allowed = false, min = 0.0)
  ],
  invariants = [
    keys_subset_of(from = clean, col = "group")
  ],
  name = "income_summary",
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

  summary_stats = rn(
    command = <{
      means <- aggregate(income ~ group, data = clean, FUN = mean)
      counts <- as.integer(table(clean$group)[means$group])
      data.frame(group = means$group, n = counts, avg_income = means$income)
    }>,
    deps = [clean],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [clean: clean_schema],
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

  -- Strict contracts pass and evidence is attached to each node.
  check(expect_equal(contract_check(read_node(p.clean), clean_contract).status, "pass"))
  check(expect_equal(contract_check(read_node(p.summary_stats), summary_contract).status, "pass"))
  check(expect_equal(nrow(read_node(p.clean)), 10))
  check(expect_equal(nrow(read_node(p.summary_stats)), 3))

  ev_clean = explain(p.clean).contract_evidence
  check(expect_equal(ev_clean.output.verification.status, "pass"))
  check(expect_equal(ev_clean.output.verification.authority, "t_verified"))

  ev_summary = explain(p.summary_stats).contract_evidence
  check(expect_equal(ev_summary.output.verification.status, "pass"))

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

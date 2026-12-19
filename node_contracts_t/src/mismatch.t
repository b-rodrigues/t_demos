-- Static contract mismatch demo.
-- Run: t check --schema src/mismatch.t
-- This file is expected to FAIL static checking with a contract_mismatch
-- diagnostic: `raw` allows "high", but `narrow` forbids it.

wide = contract(columns = [
  group: col("string", in_set = ["low", "mid", "high"])
])

narrow = contract(columns = [
  group: col("string", in_set = ["low", "mid"])
])

p = pipeline {
  raw = rn(
    command = <{ data.frame(group = c("low", "high")) }>,
    serializer = ^csv,
    out_contract = wide
  )

  model = rn(
    command = <{ raw }>,
    deps = [raw],
    deserializer = ^csv,
    serializer = ^csv,
    in_contract = [raw: narrow]
  )
}

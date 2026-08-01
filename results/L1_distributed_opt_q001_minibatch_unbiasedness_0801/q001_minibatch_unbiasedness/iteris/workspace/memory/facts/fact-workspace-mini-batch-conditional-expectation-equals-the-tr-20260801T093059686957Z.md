---
fact_id: fact:workspace:mini-batch-conditional-expectation-equals-the-tr:20260801T093059686957Z
problem_id: workspace
source_project: workspace
source_task: task-initial-source-exploration-run-20260801t092856994089z
predecessors:
  - fact:workspace:run-20260801T092856994089Z:source-problem
status: verified
fact_type: theorem
review_level: verified
claim_policy: stable_claim
claim_summary: "Mini-batch conditional expectation equals the true gradient"
verification: verify-20260801T093138628313Z-fact-mini-batch-conditional-expectation-
---

## statement

Assume that for each worker i=1,...,M, E[g_i | x] = ∇f(x). Then for the mini-batch estimator \bar g = (1/M) \sum_{i=1}^M g_i, we have E[\bar g | x] = ∇f(x). Proof: by linearity of conditional expectation, E[\bar g | x] = E[(1/M) \sum_i g_i | x] = (1/M) \sum_i E[g_i | x] = (1/M) \sum_i ∇f(x) = ∇f(x).

## notes

Direct proof of the source problem by linearity of conditional expectation.

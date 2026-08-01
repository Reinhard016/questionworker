---
fact_id: fact:workspace:run-20260801T092856994089Z:source-problem
problem_id: workspace
source_project: workspace
source_task: task-initial-source-exploration-run-20260801t092856994089z
predecessors: []
status: submitted
fact_type: source_problem
review_level: none
claim_policy: stable_claim
claim_summary: "The source problem has been recorded for Iteris project work."
verification: null
---

## statement

﻿# q001_minibatch_unbiasedness ## Title Conditional unbiasedness of a mini-batch estimator ## Category Primary category: distributed_optimization Secondary tags: stochastic, mini_batch ## Problem There are `M` workers. Conditioned on the current point `x`, worker `i` returns a random vector `g_i`. Assume \[ \mathbb{E}[g_i\mid x]=\nabla f(x) \] for every `i=1,\ldots,M`. Define the mini-batch estimator \[ \bar g=\frac{1}{M}\sum_{i=1}^M g_i. \] Prove that \[ \mathbb{E}[\bar g\mid x]=\nabla f(x). \] ## Expected Output A rigorous proof using linearity of conditional expectation.

## notes

Source file: sources/profile.md. Exploration artifact: artifacts/runs/run-20260801T092856994089Z/exploration.md.

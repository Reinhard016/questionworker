# q001_minibatch_unbiasedness

## Problem
Given `E[g_i | x] = \nabla f(x)` for each worker `i`, show that
`E[\bar g | x] = \nabla f(x)` for `\bar g = (1/M)\sum_{i=1}^M g_i`.

## Facts
- `fact:workspace:run-20260801T092856994089Z:source-problem` - submitted
- `fact:workspace:mini-batch-conditional-expectation-equals-the-tr:20260801T093059686957Z` - verified ([verification](../../verification/results/verify-20260801T093138628313Z-fact-mini-batch-conditional-expectation-.json))

## Assembly
By the verified theorem fact, linearity of conditional expectation gives
`E[\bar g | x] = (1/M)\sum_i E[g_i | x] = (1/M)\sum_i \nabla f(x) = \nabla f(x)`.

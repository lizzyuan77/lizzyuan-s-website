# Blog 11: Bayesian SVAR and Monetary Policy

This folder contains the complete analysis for Blog Post 11, **“When the Fed
Tightens, What Happens Next?”** The project estimates a Bayesian structural
vector autoregression and asks how US industrial production, consumer prices,
unemployment, and the federal funds rate respond to an unexpected monetary-
policy tightening.

The analysis is deliberately compact enough to audit. It downloads four
monthly FRED series, estimates a six-lag Bayesian VAR with four Gibbs-sampling
chains, checks MCMC convergence, identifies a monetary-policy shock through a
recursive ordering, and constructs posterior impulse responses with 68% and
95% credible intervals.

## Quick start

### 1. Install R and the required package

The analysis requires R and `ggplot2`. Install the package once from R:

```r
install.packages("ggplot2")
```

No specialized Bayesian package is required. The Gibbs sampler, convergence
checks, stability test, and impulse-response calculations are implemented in
`analysis.R` using base R matrix operations.

### 2. Run the complete analysis

From this `post11` folder:

```sh
Rscript analysis.R
```

From the repository root:

```sh
Rscript blog/posts/post11/analysis.R
```

On the first run, the script downloads the official FRED CSV files. Later runs
reuse those unchanged source files. Delete a source CSV only when you
intentionally want to retrieve a revised FRED vintage.

### 3. Confirm the checked run

The console should report approximately:

```text
Sample: 1986-01-01 to 2007-12-01
Monthly observations: 264
VAR lags: 6
Retained MCMC draws: 5000
Stable posterior draw share: 0.912
Largest monitored R-hat: 1.000
Smallest monitored ESS: 1673
```

Small numerical differences can occur across R and operating-system versions.
The random seeds are fixed, so the checked software environment reproduces the
saved results.

## What I did, step by step

1. **Collected the data.** I downloaded monthly industrial production, consumer
   prices, unemployment, and federal funds rate series from FRED.
2. **Prepared the sample.** I merged the series, kept January 1986–December
   2007, removed incomplete rows, and log-transformed the two index variables.
3. **Built the VAR.** I standardized the four variables and created a
   six-month-lag system in which each variable depends on its own history and
   the histories of the other variables.
4. **Specified the Bayesian model.** I used a prior that favors persistence in
   each variable's first lag while shrinking other and longer-lag effects
   toward zero.
5. **Estimated the posterior.** I ran four Gibbs-sampling chains, discarded
   burn-in draws, thinned the chains, and retained 5,000 posterior draws.
6. **Checked the computation.** I compared trace plots, R-hat, and effective
   sample size across chains and removed dynamically unstable VAR draws.
7. **Identified the policy shock.** Using a recursive ordering, I defined a
   monetary-policy surprise as an unexpected 0.25-point increase in the federal
   funds rate.
8. **Summarized the response.** I calculated 36-month impulse responses and
   plotted posterior medians with 68% and 95% credible intervals.

## Economic question and identification

The model asks what happens after an unexpected 0.25-percentage-point increase
in the federal funds rate. Variables are ordered as:

1. log industrial production;
2. log consumer prices;
3. unemployment rate; and
4. federal funds rate.

The recursive identification assumes that the policy rate can respond within
the month to the other variables, while those slower-moving variables respond
to a policy innovation only with a delay. This restriction gives one reduced-
form innovation a structural monetary-policy interpretation. It is an
identifying assumption, not a result of the estimation.

The sample ends in December 2007 to avoid combining the conventional policy-
rate regime with the post-2008 zero-lower-bound period and the pandemic. The
tradeoff is that the results describe an earlier monetary-policy regime.

## Bayesian model and MCMC

The reduced-form VAR has six monthly lags and Gaussian errors. A conjugate
matrix-normal/inverse-Wishart prior centers each variable's first own lag near
0.8, centers other coefficients at zero, and shrinks longer lags more tightly.

Four Gibbs chains each run for 4,000 iterations. The first 1,500 iterations are
discarded and every second remaining iteration is retained, leaving 1,250
draws per chain and 5,000 total draws. The script monitors a policy-rate
coefficient and the policy-equation residual variance using trace plots,
R-hat, and an autocorrelation-based effective sample size. Posterior impulse
responses use 3,000 randomly selected stable draws.

## Folder guide

```text
post11/
├── analysis.R                 # data, MCMC, diagnostics, and figures
├── index.qmd                  # article source
├── post.css                   # article styling
├── data/
│   ├── source/                # unchanged FRED downloads
│   └── processed/             # merged and transformed monthly data
├── results/                   # diagnostics, settings, and IRF tables
└── figures/                   # all article figures
```

## Output guide

| File | Purpose |
|---|---|
| `results/convergence_diagnostics.csv` | R-hat and effective sample size |
| `results/posterior_monitor_draws.csv` | Draws behind the trace plots |
| `results/impulse_responses.csv` | Posterior medians and credible intervals |
| `results/irf_key_horizons.csv` | Responses at 0, 6, 12, 24, and 36 months |
| `results/model_settings.csv` | Sample, lag, chain, and shock settings |
| `results/run_summary.txt` | Compact replication check |
| `figures/macro_series.png` | Historical input series |
| `figures/mcmc_diagnostics.png` | Four-chain trace diagnostics |
| `figures/monetary_policy_irfs.png` | Posterior impulse responses |

Do not manually edit files under `data/processed/`, `results/`, or `figures/`.
They are overwritten when `analysis.R` runs.

## Data sources

All series are obtained programmatically from the Federal Reserve Bank of St.
Louis FRED database:

- `INDPRO`: Industrial Production: Total Index;
- `CPIAUCSL`: Consumer Price Index for All Urban Consumers;
- `UNRATE`: US unemployment rate; and
- `FEDFUNDS`: effective federal funds rate.

The industrial-production and federal-funds-rate series originate with the
Federal Reserve Board. CPI and unemployment originate with the US Bureau of
Labor Statistics.

## Interpretation limits

- Recursive ordering is only one possible structural identification.
- A four-variable VAR omits information available to actual policymakers.
- The prior and lag length affect the posterior responses.
- MCMC convergence indicates computational stability, not causal validity.
- Credible intervals quantify posterior uncertainty conditional on the model;
  they do not include uncertainty about every possible model specification.

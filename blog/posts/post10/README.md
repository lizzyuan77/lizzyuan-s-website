# Blog 10: Predicting Community Violent-Crime Rates

This folder contains the complete, reproducible analysis for Blog Post 10:
**“Can Socioeconomic Conditions Predict Community Crime Rates?”**

The project uses the UCI **Communities and Crime** dataset to ask a focused
prediction question: how accurately can historical socioeconomic, housing,
and community characteristics predict a community's normalized violent-crime
rate?

The data contain 1,994 US communities. The analysis compares three approaches:

1. a simple benchmark that predicts the training-set mean;
2. a tuned random forest; and
3. tuned gradient boosting.

The random forest performs best on the held-out test set, with an RMSE of
**0.138** and an R-squared of **0.618**. These values describe predictive
accuracy on this historical dataset; they do not establish that any predictor
causes crime.

## Quick start

### 1. Install R and the required packages

The analysis requires R and four packages. Run this command once in R:

```r
install.packages(c("dplyr", "ggplot2", "randomForest", "gbm"))
```

The checked results were generated with R 4.6.1, dplyr 1.2.1, ggplot2 4.0.3,
randomForest 4.7-1.2, and gbm 2.3.1. Newer package versions may produce very
small numerical differences.

### 2. Run the analysis

From this `post10` folder, run:

```sh
Rscript analysis.R
```

The script also works when called from the repository root:

```sh
Rscript blog/posts/post10/analysis.R
```

No manual data cleaning is required. The script finds its own folder, reads
the source files, rebuilds every model, and replaces the generated tables and
figures with a fresh set.

### 3. Confirm that the run completed

At the end, the console should report approximately:

```text
Observations: 1994
Training observations: 1596
Test observations: 398
Predictors retained: 91
Race variables excluded: 15
High-missingness variables excluded: 16
Winning model: Random forest
```

The main results are written to `results/model_metrics.csv`. The figures used
in the article are written to `figures/`.

## What the analysis does

`analysis.R` performs the complete workflow in a fixed, reproducible order:

1. reads the official UCI metadata and assigns all 128 column names;
2. removes identifiers and variables that should not be model inputs;
3. excludes direct racial-composition and race-specific income variables;
4. removes predictors with more than 20% missing data;
5. creates a target-stratified 80/20 training and test split;
6. estimates missing-value medians using training data only;
7. tunes both machine-learning models with five-fold cross-validation inside
   the training set;
8. refits the selected settings on all training observations;
9. evaluates each final model once on the untouched test set; and
10. saves metrics, predictions, interpretation tables, and article figures.

The random seed is fixed at `20261206`, so rerunning the script with the same
software versions should reproduce the checked results.

## How to read the outputs

| File | What it tells you |
|---|---|
| `results/model_metrics.csv` | Test RMSE, MAE, and R-squared for all three approaches |
| `results/random_forest_tuning.csv` | Cross-validation results for the random-forest settings considered |
| `results/gradient_boosting_tuning.csv` | Cross-validation results for the boosting settings considered |
| `results/test_predictions.csv` | Actual and predicted test outcomes for both models |
| `results/winning_model_importance.csv` | Permutation importance from the winning random forest |
| `results/winning_model_partial_dependence.csv` | Values used in the partial-dependence figure |
| `results/missingness_audit.csv` | Missing-data share and keep/drop decision for each candidate predictor |
| `results/race_variable_exclusions.csv` | Direct race-related variables excluded before modeling |
| `results/run_summary.txt` | A short check of sample sizes, exclusions, and the winning model |
| `figures/` | Five figures generated directly from the analysis |

Use RMSE as the primary comparison because it penalizes large prediction
errors more heavily. MAE is a useful secondary measure of the typical error.
R-squared summarizes how much of the test-set variation is captured relative
to predicting the test mean. The outcome is normalized from 0 to 1, so these
errors are **not** measured in crimes per 100,000 residents.

## Data source

The data come from the UCI Machine Learning Repository:
[Communities and Crime](https://archive.ics.uci.edu/dataset/183/communities%2Band%2Bcrime).
They combine information from the 1990 US Census, the 1990 Law Enforcement
Management and Administrative Statistics survey, and the 1995 FBI Uniform
Crime Reports. The outcome combines murder, rape, robbery, and assault into a
normalized violent-crimes-per-capita measure.

The required official files are already stored in `data/source/`:

- `communities.data`: the observations;
- `communities.names`: variable definitions and source documentation; and
- `communities-and-crime.zip`: the original downloaded archive.

If the extracted files are missing, download the official archive from UCI,
place it at `data/source/communities-and-crime.zip`, and extract
`communities.data` and `communities.names` into the same folder. Do not edit
the original files. `analysis.R` creates the processed modeling table at
`data/processed/model_data.csv`.

## Folder guide

```text
post10/
├── analysis.R          # complete reproducible analysis
├── index.qmd           # source for the written blog post
├── post.css            # styles used by the article
├── data/
│   ├── source/         # unchanged UCI files
│   └── processed/      # model-ready data generated by analysis.R
├── results/            # metrics, audits, predictions, and interpretation data
└── figures/            # figures generated by analysis.R
```

To change the analysis, edit `analysis.R` and rerun it. Do not manually edit
files under `data/processed/`, `results/`, or `figures/`, because the script
will overwrite them.

## Modeling and fairness decisions

The primary models exclude direct racial-composition variables and
race-specific income measures. This is a deliberate boundary, but it does not
make the model fair by itself. Retained housing, income, and neighborhood
variables can still encode the effects of segregation and structural
inequality. The exclusion list is saved so the decision can be inspected.

This is a community-level prediction exercise. The models should not be used
to score individuals, allocate policing, or infer that a high-importance
variable causes crime.

## Important limitations

- The data are historical and do not describe present-day crime patterns.
- Most variables are normalized, which makes the results less intuitive in
  real-world units.
- UCI reports that some unmatched communities were omitted, with many of the
  omitted communities located in the Midwest.
- Feature importance and partial dependence describe model behavior, not
  causal effects.
- Both models underpredict some of the highest-crime communities, so average
  performance conceals important errors at the upper end of the outcome.

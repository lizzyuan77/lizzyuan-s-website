suppressPackageStartupMessages({
  library(dplyr)
  library(ggplot2)
})

# Make the script portable: all paths are resolved relative to this file.
all_args <- commandArgs(trailingOnly = FALSE)
file_arg <- grep("^--file=", all_args, value = TRUE)
project_dir <- if (length(file_arg)) {
  dirname(normalizePath(sub("^--file=", "", file_arg[1])))
} else {
  normalizePath(getwd())
}
setwd(project_dir)

local_library <- file.path(project_dir, "Rlib")
if (dir.exists(local_library)) .libPaths(c(local_library, .libPaths()))

if (!requireNamespace("randomForest", quietly = TRUE) ||
    !requireNamespace("gbm", quietly = TRUE)) {
  stop(
    "Install required packages with: ",
    "install.packages(c('randomForest', 'gbm'))"
  )
}

set.seed(20261206)

dir.create("data/processed", recursive = TRUE, showWarnings = FALSE)
dir.create("figures", recursive = TRUE, showWarnings = FALSE)
dir.create("results", recursive = TRUE, showWarnings = FALSE)

names_path <- "data/source/communities.names"
data_path <- "data/source/communities.data"
if (!file.exists(names_path) || !file.exists(data_path)) {
  stop("Missing UCI source files. See README.md for download instructions.")
}

# Parse the official attribute declarations instead of maintaining a separate,
# error-prone list of 128 column names.
attribute_lines <- grep(
  "^@attribute ",
  readLines(names_path, warn = FALSE),
  value = TRUE
)
column_names <- sub("^@attribute[[:space:]]+([^[:space:]]+).*$", "\\1",
                    attribute_lines)

crime_raw <- read.csv(
  data_path,
  header = FALSE,
  na.strings = "?",
  stringsAsFactors = FALSE,
  check.names = FALSE
)
stopifnot(ncol(crime_raw) == length(column_names))
names(crime_raw) <- column_names

target_name <- "ViolentCrimesPerPop"
non_predictive <- c("state", "county", "community", "communityname", "fold")

# The primary model deliberately excludes direct racial-composition measures
# and race-specific income measures. This does not guarantee fairness because
# retained socioeconomic variables may still act as proxies.
race_pattern <- "race|racial|white|black|asian|hisp|indian|minor"
race_variables <- names(crime_raw)[
  grepl(race_pattern, tolower(names(crime_raw)))
]

candidate_names <- setdiff(
  names(crime_raw),
  c(target_name, non_predictive, race_variables)
)

crime_numeric <- crime_raw |>
  select(all_of(c(target_name, candidate_names))) |>
  mutate(across(everything(), as.numeric))

# Drop predictors with more than 20% missingness. This removes most LEMAS
# police-survey variables, whose coverage is much narrower than the Census data.
missing_share <- sapply(crime_numeric[candidate_names], function(x) mean(is.na(x)))
names(missing_share) <- candidate_names
missing_variables <- names(missing_share)
high_missing <- names(missing_share[missing_share > 0.20])
predictor_names <- setdiff(candidate_names, high_missing)

model_data <- crime_numeric |>
  select(all_of(c(target_name, predictor_names))) |>
  filter(!is.na(.data[[target_name]]))

write.csv(model_data, "data/processed/model_data.csv", row.names = FALSE)
write.csv(
  tibble(
    variable = missing_variables,
    missing_share = as.numeric(missing_share),
    kept = missing_variables %in% predictor_names,
    exclusion_reason = case_when(
      missing_variables %in% high_missing ~ "more than 20% missing",
      TRUE ~ ""
    )
  ),
  "results/missingness_audit.csv",
  row.names = FALSE
)
write.csv(
  tibble(variable = race_variables, exclusion_reason = "direct race measure"),
  "results/race_variable_exclusions.csv",
  row.names = FALSE
)

# Stratify the 80/20 split by target quintile so both partitions contain the
# full range of violent-crime outcomes.
make_strata <- function(y, groups = 5) {
  breaks <- unique(quantile(y, probs = seq(0, 1, length.out = groups + 1),
                            na.rm = TRUE))
  cut(y, breaks = breaks, include.lowest = TRUE, labels = FALSE)
}

strata <- make_strata(model_data[[target_name]])
test_index <- unlist(lapply(split(seq_len(nrow(model_data)), strata), function(idx) {
  sample(idx, size = max(1, round(0.20 * length(idx))))
}))

test_raw <- model_data[test_index, , drop = FALSE]
train_raw <- model_data[-test_index, , drop = FALSE]

fit_medians <- function(df, predictors) {
  vapply(df[predictors], function(x) median(x, na.rm = TRUE), numeric(1))
}

apply_medians <- function(df, predictors, medians) {
  out <- df
  for (name in predictors) {
    out[[name]][is.na(out[[name]])] <- medians[[name]]
  }
  out
}

metric_row <- function(actual, predicted, model) {
  tibble(
    model = model,
    RMSE = sqrt(mean((actual - predicted)^2)),
    MAE = mean(abs(actual - predicted)),
    R_squared = 1 - sum((actual - predicted)^2) /
      sum((actual - mean(actual))^2)
  )
}

# Five stratified folds for all hyperparameter selection. Fold-specific median
# imputation prevents validation information from entering preprocessing.
train_strata <- make_strata(train_raw[[target_name]])
fold_id <- integer(nrow(train_raw))
for (idx in split(seq_len(nrow(train_raw)), train_strata)) {
  fold_id[idx] <- sample(rep(seq_len(5), length.out = length(idx)))
}

rf_grid <- expand.grid(
  mtry_fraction = c(0.15, 0.33),
  nodesize = c(5, 10),
  stringsAsFactors = FALSE
)

rf_cv <- bind_rows(lapply(seq_len(nrow(rf_grid)), function(grid_row) {
  bind_rows(lapply(seq_len(5), function(fold) {
    fold_train_raw <- train_raw[fold_id != fold, , drop = FALSE]
    fold_valid_raw <- train_raw[fold_id == fold, , drop = FALSE]
    fold_medians <- fit_medians(fold_train_raw, predictor_names)
    fold_train <- apply_medians(fold_train_raw, predictor_names, fold_medians)
    fold_valid <- apply_medians(fold_valid_raw, predictor_names, fold_medians)
    mtry_value <- max(
      1,
      round(rf_grid$mtry_fraction[grid_row] * length(predictor_names))
    )
    model <- randomForest::randomForest(
      x = fold_train[predictor_names],
      y = fold_train[[target_name]],
      ntree = 300,
      mtry = mtry_value,
      nodesize = rf_grid$nodesize[grid_row]
    )
    prediction <- predict(model, newdata = fold_valid[predictor_names])
    metric_row(fold_valid[[target_name]], prediction, "Random forest") |>
      mutate(
        fold = fold,
        mtry_fraction = rf_grid$mtry_fraction[grid_row],
        mtry = mtry_value,
        nodesize = rf_grid$nodesize[grid_row]
      )
  }))
}))

rf_tuning <- rf_cv |>
  group_by(mtry_fraction, mtry, nodesize) |>
  summarise(
    cv_RMSE = mean(RMSE),
    cv_MAE = mean(MAE),
    .groups = "drop"
  ) |>
  arrange(cv_RMSE)
best_rf <- rf_tuning[1, ]

gbm_grid <- expand.grid(
  n.trees = c(500, 1000),
  interaction.depth = c(1, 3),
  shrinkage = 0.03,
  stringsAsFactors = FALSE
)

gbm_cv <- bind_rows(lapply(seq_len(nrow(gbm_grid)), function(grid_row) {
  bind_rows(lapply(seq_len(5), function(fold) {
    fold_train_raw <- train_raw[fold_id != fold, , drop = FALSE]
    fold_valid_raw <- train_raw[fold_id == fold, , drop = FALSE]
    fold_medians <- fit_medians(fold_train_raw, predictor_names)
    fold_train <- apply_medians(fold_train_raw, predictor_names, fold_medians)
    fold_valid <- apply_medians(fold_valid_raw, predictor_names, fold_medians)
    model <- gbm::gbm.fit(
      x = as.matrix(fold_train[predictor_names]),
      y = fold_train[[target_name]],
      distribution = "gaussian",
      n.trees = gbm_grid$n.trees[grid_row],
      interaction.depth = gbm_grid$interaction.depth[grid_row],
      shrinkage = gbm_grid$shrinkage[grid_row],
      n.minobsinnode = 10,
      bag.fraction = 0.8,
      verbose = FALSE
    )
    prediction <- predict(
      model,
      newdata = as.matrix(fold_valid[predictor_names]),
      n.trees = gbm_grid$n.trees[grid_row]
    )
    metric_row(fold_valid[[target_name]], prediction, "Gradient boosting") |>
      mutate(
        fold = fold,
        n.trees = gbm_grid$n.trees[grid_row],
        interaction.depth = gbm_grid$interaction.depth[grid_row],
        shrinkage = gbm_grid$shrinkage[grid_row]
      )
  }))
}))

gbm_tuning <- gbm_cv |>
  group_by(n.trees, interaction.depth, shrinkage) |>
  summarise(
    cv_RMSE = mean(RMSE),
    cv_MAE = mean(MAE),
    .groups = "drop"
  ) |>
  arrange(cv_RMSE)
best_gbm <- gbm_tuning[1, ]

write.csv(rf_tuning, "results/random_forest_tuning.csv", row.names = FALSE)
write.csv(gbm_tuning, "results/gradient_boosting_tuning.csv", row.names = FALSE)

# Refit the selected specifications using all training observations, then touch
# the held-out test set once for the final model comparison.
training_medians <- fit_medians(train_raw, predictor_names)
train <- apply_medians(train_raw, predictor_names, training_medians)
test <- apply_medians(test_raw, predictor_names, training_medians)

benchmark_prediction <- rep(mean(train[[target_name]]), nrow(test))

rf_model <- randomForest::randomForest(
  x = train[predictor_names],
  y = train[[target_name]],
  ntree = 800,
  mtry = best_rf$mtry,
  nodesize = best_rf$nodesize,
  importance = TRUE
)
rf_prediction <- predict(rf_model, newdata = test[predictor_names])

gbm_model <- gbm::gbm.fit(
  x = as.matrix(train[predictor_names]),
  y = train[[target_name]],
  distribution = "gaussian",
  n.trees = best_gbm$n.trees,
  interaction.depth = best_gbm$interaction.depth,
  shrinkage = best_gbm$shrinkage,
  n.minobsinnode = 10,
  bag.fraction = 0.8,
  verbose = FALSE
)
gbm_prediction <- predict(
  gbm_model,
  newdata = as.matrix(test[predictor_names]),
  n.trees = best_gbm$n.trees
)

metrics <- bind_rows(
  metric_row(test[[target_name]], benchmark_prediction, "Mean benchmark"),
  metric_row(test[[target_name]], rf_prediction, "Random forest"),
  metric_row(test[[target_name]], gbm_prediction, "Gradient boosting")
) |>
  arrange(RMSE)
write.csv(metrics, "results/model_metrics.csv", row.names = FALSE)

predictions <- bind_rows(
  tibble(actual = test[[target_name]], predicted = benchmark_prediction,
         model = "Mean benchmark"),
  tibble(actual = test[[target_name]], predicted = rf_prediction,
         model = "Random forest"),
  tibble(actual = test[[target_name]], predicted = gbm_prediction,
         model = "Gradient boosting")
)
write.csv(predictions, "results/test_predictions.csv", row.names = FALSE)

winning_model <- metrics$model[1]
if (winning_model == "Random forest") {
  raw_importance <- randomForest::importance(rf_model, type = 1)
  importance <- tibble(
    feature = rownames(raw_importance),
    importance = as.numeric(raw_importance[, 1])
  )
  prediction_function <- function(newdata) {
    predict(rf_model, newdata = newdata[predictor_names])
  }
} else {
  raw_importance <- summary(gbm_model, plotit = FALSE)
  importance <- tibble(
    feature = raw_importance$var,
    importance = raw_importance$rel.inf
  )
  prediction_function <- function(newdata) {
    predict(
      gbm_model,
      newdata = as.matrix(newdata[predictor_names]),
      n.trees = best_gbm$n.trees
    )
  }
}

importance <- importance |>
  filter(is.finite(importance), importance > 0) |>
  mutate(importance = 100 * importance / sum(importance)) |>
  arrange(desc(importance))
write.csv(importance, "results/winning_model_importance.csv", row.names = FALSE)

# Replace abbreviated UCI field names with reader-facing labels in figures.
feature_labels <- c(
  PctIlleg = "Births to unmarried parents (%)",
  NumIlleg = "Births to unmarried parents (count)",
  PctKids2Par = "Children in two-parent households (%)",
  PctFam2Par = "Families with two parents (%)",
  PctTeen2Par = "Teenagers in two-parent households (%)",
  PctYoungKids2Par = "Young children in two-parent households (%)",
  PctPersDenseHous = "Residents in crowded housing (%)",
  FemalePctDiv = "Women divorced (%)",
  pctWInvInc = "Households with investment income (%)",
  HousVacant = "Vacant housing units",
  PctLargHouseFam = "Large family households (%)",
  NumUnderPov = "Residents below poverty line (count)"
)
display_feature <- function(x) {
  out <- unname(feature_labels[x])
  out[is.na(out)] <- x[is.na(out)]
  out
}

top_features <- head(importance$feature, 2)
partial_dependence <- bind_rows(lapply(top_features, function(feature_name) {
  grid <- seq(
    quantile(train[[feature_name]], 0.05),
    quantile(train[[feature_name]], 0.95),
    length.out = 50
  )
  tibble(
    feature = feature_name,
    value = grid,
    prediction = vapply(grid, function(value) {
      modified <- train
      modified[[feature_name]] <- value
      mean(prediction_function(modified))
    }, numeric(1))
  )
}))
write.csv(
  partial_dependence,
  "results/winning_model_partial_dependence.csv",
  row.names = FALSE
)

theme_set(theme_minimal(base_size = 12))

p_distribution <- ggplot(model_data, aes(.data[[target_name]])) +
  geom_histogram(bins = 30, fill = "#2B6F83", color = "white") +
  labs(
    title = "Violent-crime rates vary widely across communities",
    subtitle = "UCI outcome normalized to the interval from 0 to 1",
    x = "Normalized violent crimes per capita",
    y = "Number of communities"
  )
ggsave("figures/outcome_distribution.png", p_distribution,
       width = 7.5, height = 4.5, dpi = 180)

p_metrics <- metrics |>
  mutate(model = factor(model, levels = rev(model))) |>
  ggplot(aes(RMSE, model)) +
  geom_col(fill = "#2B6F83", width = 0.65) +
  geom_text(aes(label = sprintf("%.3f", RMSE)), hjust = -0.12, size = 3.8) +
  scale_x_continuous(expand = expansion(mult = c(0, 0.14))) +
  labs(
    title = "Final test-set prediction error",
    subtitle = "Lower RMSE is better; test data were not used for tuning",
    x = "RMSE",
    y = NULL
  ) +
  theme(panel.grid.major.y = element_blank())
ggsave("figures/model_comparison.png", p_metrics,
       width = 7.5, height = 4.4, dpi = 180)

p_predictions <- predictions |>
  filter(model != "Mean benchmark") |>
  ggplot(aes(actual, predicted)) +
  geom_abline(slope = 1, intercept = 0, color = "gray50", linewidth = 0.6) +
  geom_point(alpha = 0.60, color = "#2B6F83") +
  facet_wrap(~model) +
  coord_equal() +
  labs(
    title = "Out-of-sample predictions versus actual crime rates",
    subtitle = "The 45-degree line represents perfect prediction",
    x = "Actual normalized violent-crime rate",
    y = "Predicted normalized violent-crime rate"
  )
ggsave("figures/test_predictions.png", p_predictions,
       width = 8.5, height = 4.4, dpi = 180)

p_importance <- importance |>
  slice_head(n = 12) |>
  mutate(feature_label = reorder(display_feature(feature), importance)) |>
  ggplot(aes(importance, feature_label)) +
  geom_col(fill = "#D47A45", width = 0.7) +
  labs(
    title = paste("What drives the", tolower(winning_model), "predictions?"),
    subtitle = "Predictive importance is not evidence of causation",
    x = "Share of total importance (%)",
    y = NULL
  ) +
  theme(panel.grid.major.y = element_blank())
ggsave("figures/feature_importance.png", p_importance,
       width = 7.8, height = 5.2, dpi = 180)

p_partial <- ggplot(partial_dependence, aes(value, prediction)) +
  geom_line(color = "#2B6F83", linewidth = 1) +
  facet_wrap(~factor(display_feature(feature), levels = display_feature(top_features)),
             scales = "free_x") +
  labs(
    title = "Partial dependence for the two most important predictors",
    subtitle = paste("Average", tolower(winning_model),
                     "prediction while varying one feature"),
    x = "Predictor value (normalized)",
    y = "Average predicted violent-crime rate"
  )
ggsave("figures/partial_dependence.png", p_partial,
       width = 8.2, height = 4.4, dpi = 180)

writeLines(
  c(
    paste("Observations:", nrow(model_data)),
    paste("Training observations:", nrow(train)),
    paste("Test observations:", nrow(test)),
    paste("Predictors retained:", length(predictor_names)),
    paste("Race variables excluded:", length(race_variables)),
    paste("High-missingness variables excluded:", length(high_missing)),
    paste("Winning model:", winning_model)
  ),
  "results/run_summary.txt"
)

cat(readLines("results/run_summary.txt"), sep = "\n")
cat("\n\nFinal test metrics:\n")
print(metrics)
cat("\nTop features:\n")
print(head(importance, 12))

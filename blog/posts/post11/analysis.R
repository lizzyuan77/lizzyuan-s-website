#!/usr/bin/env Rscript

# Blog 11: Bayesian SVAR with MCMC
# Reproducibly downloads FRED data, estimates a Bayesian VAR with a Gibbs
# sampler, identifies a monetary-policy shock recursively, and saves every
# table and figure used in the article.

suppressPackageStartupMessages({
  library(ggplot2)
})

args <- commandArgs(trailingOnly = FALSE)
file_arg <- grep("^--file=", args, value = TRUE)
script_path <- if (length(file_arg)) sub("^--file=", "", file_arg[1]) else "analysis.R"
base_dir <- normalizePath(dirname(script_path), mustWork = FALSE)

paths <- list(
  source = file.path(base_dir, "data", "source"),
  processed = file.path(base_dir, "data", "processed"),
  results = file.path(base_dir, "results"),
  figures = file.path(base_dir, "figures")
)
invisible(lapply(paths, dir.create, recursive = TRUE, showWarnings = FALSE))

series <- c("INDPRO", "CPIAUCSL", "UNRATE", "FEDFUNDS")
series_names <- c(
  INDPRO = "Industrial production",
  CPIAUCSL = "Consumer prices",
  UNRATE = "Unemployment rate",
  FEDFUNDS = "Federal funds rate"
)

download_fred <- function(id) {
  destination <- file.path(paths$source, paste0(id, ".csv"))
  url <- paste0("https://fred.stlouisfed.org/graph/fredgraph.csv?id=", id)
  if (!file.exists(destination)) {
    message("Downloading ", id, " from FRED")
    download.file(url, destination, mode = "wb", quiet = TRUE)
  }
  dat <- read.csv(destination, na.strings = c(".", "NA", ""), check.names = FALSE)
  names(dat)[1:2] <- c("date", id)
  dat$date <- as.Date(dat$date)
  dat
}

raw_list <- lapply(series, download_fred)
macro <- Reduce(function(x, y) merge(x, y, by = "date", all = FALSE), raw_list)
macro <- macro[macro$date >= as.Date("1986-01-01") &
                 macro$date <= as.Date("2007-12-01"), ]
macro <- macro[complete.cases(macro), ]
stopifnot(nrow(macro) >= 250)

write.csv(macro, file.path(paths$processed, "fred_monthly_1986_2007.csv"), row.names = FALSE)

# Levels are used in the VAR. Logs multiplied by 100 make responses in the
# first two variables approximately percentage changes.
model_data <- data.frame(
  date = macro$date,
  log_industrial_production = 100 * log(macro$INDPRO),
  log_cpi = 100 * log(macro$CPIAUCSL),
  unemployment_rate = macro$UNRATE,
  federal_funds_rate = macro$FEDFUNDS
)
write.csv(model_data, file.path(paths$processed, "model_data.csv"), row.names = FALSE)

variable_names <- c(
  "Industrial production",
  "Consumer prices",
  "Unemployment rate",
  "Federal funds rate"
)
y_original <- as.matrix(model_data[, -1])
y_means <- colMeans(y_original)
y_sds <- apply(y_original, 2, sd)
y <- scale(y_original, center = y_means, scale = y_sds)

make_var_matrices <- function(y, lags) {
  n <- nrow(y)
  m <- ncol(y)
  target <- y[(lags + 1):n, , drop = FALSE]
  x <- matrix(1, nrow = n - lags, ncol = 1 + m * lags)
  for (lag in seq_len(lags)) {
    cols <- (2 + (lag - 1) * m):(1 + lag * m)
    x[, cols] <- y[(lags + 1 - lag):(n - lag), , drop = FALSE]
  }
  list(x = x, y = target)
}

lags <- 6L
matrices <- make_var_matrices(y, lags)
x <- matrices$x
y_target <- matrices$y
t_obs <- nrow(y_target)
m <- ncol(y_target)
k <- ncol(x)

# Conjugate matrix-normal/inverse-Wishart prior. The own first lag is centered
# at 0.8; other coefficients are centered at zero. Prior variances shrink
# longer lags more strongly.
b0 <- matrix(0, nrow = k, ncol = m)
for (j in seq_len(m)) b0[1 + j, j] <- 0.8
lambda <- 0.30
v0_diag <- c(10, unlist(lapply(seq_len(lags), function(lag) {
  rep((lambda / lag)^2, m)
})))
v0 <- diag(v0_diag)
v0_inv <- diag(1 / v0_diag)
s0 <- diag(m)
nu0 <- m + 2

vn <- solve(v0_inv + crossprod(x))
bn <- vn %*% (v0_inv %*% b0 + crossprod(x, y_target))

draw_matrix_normal <- function(mean_matrix, row_cov, col_cov) {
  z <- matrix(rnorm(nrow(mean_matrix) * ncol(mean_matrix)),
              nrow = nrow(mean_matrix))
  t(chol(row_cov)) %*% z %*% chol(col_cov) + mean_matrix
}

draw_inverse_wishart <- function(df, scale) {
  precision <- rWishart(1, df = df, Sigma = solve(scale))[, , 1]
  solve(precision)
}

run_chain <- function(seed, iterations, burn, thin) {
  set.seed(seed)
  b <- solve(crossprod(x), crossprod(x, y_target))
  residuals <- y_target - x %*% b
  sigma <- crossprod(residuals) / nrow(residuals)
  keep_iterations <- seq.int(burn + 1L, iterations, by = thin)
  n_keep <- length(keep_iterations)
  b_draws <- array(NA_real_, dim = c(n_keep, k, m))
  sigma_draws <- array(NA_real_, dim = c(n_keep, m, m))
  keep_index <- 0L

  for (iteration in seq_len(iterations)) {
    b <- draw_matrix_normal(bn, vn, sigma)
    residuals <- y_target - x %*% b
    prior_distance <- b - b0
    conditional_scale <- s0 + crossprod(residuals) +
      crossprod(prior_distance, v0_inv %*% prior_distance)
    sigma <- draw_inverse_wishart(nu0 + t_obs + k, conditional_scale)

    if (iteration %in% keep_iterations) {
      keep_index <- keep_index + 1L
      b_draws[keep_index, , ] <- b
      sigma_draws[keep_index, , ] <- sigma
    }
  }
  list(b = b_draws, sigma = sigma_draws)
}

iterations <- 4000L
burn <- 1500L
thin <- 2L
n_chains <- 4L
chains <- lapply(seq_len(n_chains), function(chain) {
  message("Running MCMC chain ", chain, " of ", n_chains)
  run_chain(20261211 + chain, iterations, burn, thin)
})

rhat <- function(chain_matrix) {
  n <- nrow(chain_matrix)
  chain_means <- colMeans(chain_matrix)
  within <- mean(apply(chain_matrix, 2, var))
  between <- n * var(chain_means)
  variance_hat <- ((n - 1) / n) * within + between / n
  max(1, sqrt(variance_hat / within))
}

effective_size <- function(chain_matrix, max_lag = 200L) {
  n <- nrow(chain_matrix)
  max_lag <- min(max_lag, n - 1L)
  autocorrelations <- sapply(seq_len(ncol(chain_matrix)), function(j) {
    as.numeric(acf(chain_matrix[, j], lag.max = max_lag,
                   plot = FALSE, demean = TRUE)$acf[-1])
  })
  mean_rho <- rowMeans(autocorrelations)
  positive <- mean_rho[mean_rho > 0]
  tau <- 1 + 2 * sum(positive)
  n * ncol(chain_matrix) / max(tau, 1)
}

policy_own_lag <- do.call(cbind, lapply(chains, function(chain) {
  chain$b[, 1 + m, m]
}))
policy_variance <- do.call(cbind, lapply(chains, function(chain) {
  chain$sigma[, m, m]
}))

diagnostics <- data.frame(
  parameter = c("Policy-rate own first lag", "Policy-equation residual variance"),
  r_hat = c(rhat(policy_own_lag), rhat(policy_variance)),
  effective_sample_size = c(effective_size(policy_own_lag),
                            effective_size(policy_variance))
)
write.csv(diagnostics, file.path(paths$results, "convergence_diagnostics.csv"),
          row.names = FALSE)

trace_frame <- function(values, label) {
  data.frame(
    draw = rep(seq_len(nrow(values)), times = ncol(values)),
    value = as.vector(values),
    chain = factor(rep(seq_len(ncol(values)), each = nrow(values))),
    parameter = label
  )
}
trace_data <- rbind(
  trace_frame(policy_own_lag, "Policy-rate own first lag"),
  trace_frame(policy_variance, "Policy-equation residual variance")
)
write.csv(trace_data, file.path(paths$results, "posterior_monitor_draws.csv"),
          row.names = FALSE)

theme_blog <- function() {
  theme_minimal(base_size = 12) +
    theme(
      plot.title = element_text(face = "bold", colour = "#2b2b2b"),
      plot.subtitle = element_text(colour = "#555555"),
      strip.text = element_text(face = "bold", colour = "#2f6b45"),
      panel.grid.minor = element_blank(),
      legend.position = "bottom",
      plot.background = element_rect(fill = "#fffdf6", colour = NA),
      panel.background = element_rect(fill = "#fffdf6", colour = NA)
    )
}

trace_plot <- ggplot(trace_data, aes(draw, value, colour = chain)) +
  geom_line(linewidth = 0.35, alpha = 0.75) +
  facet_wrap(~parameter, scales = "free_y", ncol = 1) +
  scale_colour_manual(values = c("#c8342b", "#2f6b45", "#3b6fb6", "#e3a92b")) +
  labs(
    title = "Four MCMC chains explore the same posterior region",
    subtitle = "Well-mixed traces should overlap without persistent trends or chain separation.",
    x = "Retained draw", y = NULL, colour = "Chain"
  ) + theme_blog()
ggsave(file.path(paths$figures, "mcmc_diagnostics.png"), trace_plot,
       width = 8.4, height = 6.2, dpi = 180)

is_stable <- function(b) {
  companion <- matrix(0, nrow = m * lags, ncol = m * lags)
  for (lag in seq_len(lags)) {
    rows <- (2 + (lag - 1) * m):(1 + lag * m)
    companion[1:m, ((lag - 1) * m + 1):(lag * m)] <- t(b[rows, , drop = FALSE])
  }
  if (lags > 1) companion[(m + 1):(m * lags), 1:(m * (lags - 1))] <- diag(m * (lags - 1))
  max(Mod(eigen(companion, only.values = TRUE)$values)) < 1
}

compute_irf <- function(b, sigma, horizon = 36L, policy_change = 0.25) {
  a <- lapply(seq_len(lags), function(lag) {
    rows <- (2 + (lag - 1) * m):(1 + lag * m)
    t(b[rows, , drop = FALSE])
  })
  impact <- t(chol(sigma))[, m]
  target_standardized <- policy_change / y_sds[m]
  impact <- impact * target_standardized / impact[m]
  response <- matrix(0, nrow = horizon + 1L, ncol = m)
  response[1, ] <- impact
  for (h in seq_len(horizon)) {
    for (lag in seq_len(min(lags, h))) {
      response[h + 1L, ] <- response[h + 1L, ] +
        a[[lag]] %*% response[h - lag + 1L, ]
    }
  }
  sweep(response, 2, y_sds, "*")
}

# Pool retained draws across chains without requiring an external array package.
draw_pairs <- list()
pair_index <- 0L
for (chain in seq_along(chains)) {
  for (draw in seq_len(dim(chains[[chain]]$b)[1])) {
    pair_index <- pair_index + 1L
    draw_pairs[[pair_index]] <- list(
      b = chains[[chain]]$b[draw, , ],
      sigma = chains[[chain]]$sigma[draw, , ]
    )
  }
}

stable_flags <- vapply(draw_pairs, function(pair) is_stable(pair$b), logical(1))
stable_pairs <- draw_pairs[stable_flags]
if (length(stable_pairs) < 1000) stop("Too few stable posterior draws for reliable IRFs")

set.seed(20261220)
irf_pairs <- stable_pairs[sample(seq_along(stable_pairs),
                                 min(3000L, length(stable_pairs)))]
irf_draws <- array(NA_real_, dim = c(length(irf_pairs), 37L, m))
for (i in seq_along(irf_pairs)) {
  irf_draws[i, , ] <- compute_irf(irf_pairs[[i]]$b, irf_pairs[[i]]$sigma)
}

summaries <- list()
index <- 0L
for (variable in seq_len(m)) {
  for (horizon in 0:36) {
    index <- index + 1L
    draws <- irf_draws[, horizon + 1L, variable]
    summaries[[index]] <- data.frame(
      variable = variable_names[variable],
      horizon = horizon,
      lower_95 = unname(quantile(draws, 0.025)),
      lower_68 = unname(quantile(draws, 0.16)),
      median = unname(median(draws)),
      upper_68 = unname(quantile(draws, 0.84)),
      upper_95 = unname(quantile(draws, 0.975))
    )
  }
}
irf_summary <- do.call(rbind, summaries)
write.csv(irf_summary, file.path(paths$results, "impulse_responses.csv"), row.names = FALSE)

irf_plot <- ggplot(irf_summary, aes(horizon, median)) +
  geom_hline(yintercept = 0, colour = "#666666", linewidth = 0.35) +
  geom_ribbon(aes(ymin = lower_95, ymax = upper_95),
              fill = "#cfe1d3", alpha = 0.65) +
  geom_ribbon(aes(ymin = lower_68, ymax = upper_68),
              fill = "#79a98a", alpha = 0.7) +
  geom_line(colour = "#c8342b", linewidth = 0.9) +
  facet_wrap(~variable, scales = "free_y", ncol = 2) +
  labs(
    title = "Responses to an unexpected 0.25-point policy-rate increase",
    subtitle = "Posterior median (red), 68% interval (dark green), and 95% interval (light green)",
    x = "Months after shock",
    y = "Response (percent for indexes; percentage points for rates)"
  ) + theme_blog()
ggsave(file.path(paths$figures, "monetary_policy_irfs.png"), irf_plot,
       width = 9.2, height = 6.8, dpi = 180)

history_long <- rbind(
  data.frame(date = macro$date, variable = "Industrial production", value = macro$INDPRO),
  data.frame(date = macro$date, variable = "Consumer prices", value = macro$CPIAUCSL),
  data.frame(date = macro$date, variable = "Unemployment rate", value = macro$UNRATE),
  data.frame(date = macro$date, variable = "Federal funds rate", value = macro$FEDFUNDS)
)
history_plot <- ggplot(history_long, aes(date, value)) +
  geom_line(colour = "#2f6b45", linewidth = 0.65) +
  facet_wrap(~variable, scales = "free_y", ncol = 2) +
  labs(
    title = "The four monthly series in the Bayesian VAR",
    subtitle = "United States, January 1986 to December 2007",
    x = NULL, y = NULL,
    caption = "Sources: Federal Reserve Board and Bureau of Labor Statistics via FRED."
  ) + theme_blog()
ggsave(file.path(paths$figures, "macro_series.png"), history_plot,
       width = 9.2, height = 6.4, dpi = 180)

settings <- data.frame(
  setting = c("sample_start", "sample_end", "monthly_observations", "var_lags",
              "mcmc_chains", "iterations_per_chain", "burn_in", "thinning",
              "retained_draws", "stable_draw_share", "irf_draws", "policy_shock_pp"),
  value = c("1986-01-01", "2007-12-01", nrow(macro), lags, n_chains,
            iterations, burn, thin, nrow(policy_own_lag) * n_chains,
            mean(stable_flags), length(irf_pairs), 0.25)
)
write.csv(settings, file.path(paths$results, "model_settings.csv"), row.names = FALSE)

key_horizons <- irf_summary[irf_summary$horizon %in% c(0, 6, 12, 24, 36), ]
write.csv(key_horizons, file.path(paths$results, "irf_key_horizons.csv"), row.names = FALSE)

summary_lines <- c(
  paste0("Sample: ", min(model_data$date), " to ", max(model_data$date)),
  paste0("Monthly observations: ", nrow(model_data)),
  paste0("VAR lags: ", lags),
  paste0("Retained MCMC draws: ", nrow(policy_own_lag) * n_chains),
  paste0("Stable posterior draw share: ", sprintf("%.3f", mean(stable_flags))),
  paste0("Largest monitored R-hat: ", sprintf("%.3f", max(diagnostics$r_hat))),
  paste0("Smallest monitored ESS: ", sprintf("%.0f", min(diagnostics$effective_sample_size)))
)
writeLines(summary_lines, file.path(paths$results, "run_summary.txt"))
writeLines(capture.output(sessionInfo()), file.path(paths$results, "session-info.txt"))

message(paste(summary_lines, collapse = "\n"))

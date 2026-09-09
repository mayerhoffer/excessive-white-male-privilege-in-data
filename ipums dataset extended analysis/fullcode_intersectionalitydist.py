r"""
run_ipums_white_male_privilege_pipeline.py

One-script IPUMS USA pipeline for the excessive White male privilege project.

It can do both steps in one run:
    1. submit and download an IPUMS USA extract using an API key
    2. build paper-ready raw and adjusted figures with bootstrap uncertainty

Run in Anaconda Prompt:
    cd %USERPROFILE%\Downloads
    python -m pip install ipumspy pandas numpy matplotlib pyarrow
    set IPUMS_API_KEY=your_key_here
    python run_ipums_white_male_privilege_pipeline.py

Run without downloading again, if the parquet already exists:
    python run_ipums_white_male_privilege_pipeline.py --analyze-only

Fast test run:
    python run_ipums_white_male_privilege_pipeline.py --bootstrap-reps 20

The default sample list is:
    1980 Census, 1990 Census, 2000 Census,
    annual ACS one-year samples 2005 through 2024.

If IPUMS rejects a current sample or variable, edit DEFAULT_SAMPLES or VARIABLES below.
"""

from __future__ import annotations

import argparse
import gc
import os
import sys
import textwrap
from pathlib import Path
from typing import Iterable, Optional

import numpy as np
import pandas as pd

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

try:
    from ipumspy import IpumsApiClient, MicrodataExtract, readers
except ImportError:
    IpumsApiClient = None
    MicrodataExtract = None
    readers = None


# ---------------------------------------------------------------------
# Main defaults
# ---------------------------------------------------------------------

API_KEY_ENVVAR = "IPUMS_API_KEY"

DEFAULT_SAMPLES = (
    ["us1980a", "us1990a", "us2000a"]
    + [f"us{year}a" for year in range(2005, 2025)]
)

VARIABLES = [
    "YEAR", "SAMPLE", "SERIAL", "PERNUM", "PERWT",
    "AGE", "SEX", "RACE", "RACED", "HISPAN", "HISPAND",
    "EMPSTAT", "EMPSTATD", "UHRSWORK", "WKSWORK2",
    "INCWAGE", "INCTOT", "INCEARN",
    "EDUC", "EDUCD", "STATEFIP", "METRO", "OCC", "IND",
    "CLASSWKR", "CLASSWKRD",
    "BPL", "BPLD", "CITIZEN", "YRIMMIG",
]

RAW_WAGE_VAR = "WEEKLY_WAGE_APPROX"
ADJ_WAGE_VAR = "ADJUSTED_WEEKLY_WAGE"

MIN_AGE = 25
MAX_AGE = 64
REQUIRE_EMPLOYED = True
FULL_TIME_FULL_YEAR = True
MIN_USUAL_HOURS = 35
MIN_WKSWORK2_CODE = 5

P_GRID = np.round(np.arange(0.10, 0.901, 0.05), 2)
BASELINE_N_BINS = 20
SENSITIVITY_BINS = [1, 5, 10, 20, 50, 100]

MIN_UNWEIGHTED_CELL_N = 50
MIN_WEIGHTED_CELL_N = 5_000.0

CI_LO = 0.025
CI_HI = 0.975

ALL_GROUPS = [
    "White men", "White women",
    "Black men", "Black women",
    "Hispanic men", "Hispanic women",
]

BRANCHES = {
    "Black": {"men": "Black men", "women": "Black women", "label": "Black/White"},
    "Hispanic": {"men": "Hispanic men", "women": "Hispanic women", "label": "Hispanic/White"},
}

CONTROL_CONTINUOUS = ["AGE", "AGE2", "UHRSWORK"]
CONTROL_CATEGORICAL = ["EDUC", "STATEFIP", "METRO", "OCC_COARSE", "IND_COARSE"]

# This is deliberately conservative. Detailed OCC and IND create very large
# dummy matrices. Coarse groups preserve the broad sorting adjustment and keep
# the script feasible on a laptop.
OCC_DIVISOR = 100
IND_DIVISOR = 100

# Set to False for paper-style figures without titles. Captions belong in TeX.
PLOT_TITLES = False


# ---------------------------------------------------------------------
# Small utilities
# ---------------------------------------------------------------------

def parse_sample_string(x: Optional[str]) -> list[str]:
    if not x:
        return list(DEFAULT_SAMPLES)
    return [s.strip() for s in x.split(",") if s.strip()]


def require_columns(df: pd.DataFrame, cols: Iterable[str], context: str) -> None:
    missing = [c for c in cols if c not in df.columns]
    if missing:
        raise RuntimeError(f"Missing columns for {context}: {', '.join(missing)}")


def save_plot(path: Path) -> None:
    plt.tight_layout()
    plt.savefig(path, dpi=300, bbox_inches="tight")
    plt.close()


def maybe_title(title: str) -> None:
    if PLOT_TITLES:
        plt.title(title)


def as_paths(x: object) -> list[Path]:
    if x is None:
        return []
    if isinstance(x, (str, Path)):
        return [Path(x)]
    if isinstance(x, dict):
        vals: Iterable[object] = x.values()
    else:
        try:
            vals = list(x)  # type: ignore[arg-type]
        except TypeError:
            return []
    out: list[Path] = []
    for v in vals:
        if isinstance(v, (str, Path)):
            out.append(Path(v))
        elif isinstance(v, dict):
            out.extend(Path(z) for z in v.values() if isinstance(z, (str, Path)))
    return out


def find_downloaded_files(downloaded: object, extract_dir: Path) -> tuple[Path, Path]:
    paths = as_paths(downloaded)
    ddi = [p for p in paths if p.suffix.lower() == ".xml"] or list(extract_dir.glob("*.xml"))
    data = [
        p for p in paths
        if p.name.endswith(".csv.gz")
        or p.name.endswith(".csv")
        or p.name.endswith(".dat.gz")
        or p.name.endswith(".dat")
    ]
    if not data:
        data = (
            list(extract_dir.glob("*.csv.gz"))
            + list(extract_dir.glob("*.csv"))
            + list(extract_dir.glob("*.dat.gz"))
            + list(extract_dir.glob("*.dat"))
        )
    if not ddi:
        raise RuntimeError(f"Could not find XML DDI file in {extract_dir}.")
    if not data:
        raise RuntimeError(f"Could not find IPUMS data file in {extract_dir}.")
    return ddi[0], data[0]


# ---------------------------------------------------------------------
# Download and basic variable construction
# ---------------------------------------------------------------------

def make_weekly_wage(df: pd.DataFrame) -> pd.DataFrame:
    out = df.copy()
    out.columns = [str(c).upper() for c in out.columns]
    if RAW_WAGE_VAR in out.columns:
        return out
    require_columns(out, ["INCWAGE", "WKSWORK2"], "weekly wage construction")
    weeks_midpoint = {1: 7.0, 2: 20.0, 3: 33.0, 4: 43.5, 5: 48.5, 6: 52.0}
    out["WEEKS_WORKED_MID"] = out["WKSWORK2"].map(weeks_midpoint)
    out[RAW_WAGE_VAR] = out["INCWAGE"] / out["WEEKS_WORKED_MID"]
    return out


def add_group_variables(df: pd.DataFrame) -> pd.DataFrame:
    out = make_weekly_wage(df)

    numeric_candidates = [
        "YEAR", "SAMPLE", "PERWT", "AGE", "SEX", "RACE", "RACED", "HISPAN", "HISPAND",
        "EMPSTAT", "EMPSTATD", "UHRSWORK", "WKSWORK2", "INCWAGE", "INCTOT", "INCEARN",
        "EDUC", "EDUCD", "STATEFIP", "METRO", "OCC", "IND", RAW_WAGE_VAR,
    ]
    for col in numeric_candidates:
        if col in out.columns:
            out[col] = pd.to_numeric(out[col], errors="coerce")

    require_columns(out, ["HISPAN", "RACE", "SEX"], "group construction")

    non_hisp = out["HISPAN"] == 0
    hisp = out["HISPAN"] != 0
    white = out["RACE"] == 1
    black = out["RACE"] == 2

    out["GROUP"] = pd.Series(pd.NA, index=out.index, dtype="object")
    out.loc[non_hisp & white & (out["SEX"] == 1), "GROUP"] = "White men"
    out.loc[non_hisp & white & (out["SEX"] == 2), "GROUP"] = "White women"
    out.loc[non_hisp & black & (out["SEX"] == 1), "GROUP"] = "Black men"
    out.loc[non_hisp & black & (out["SEX"] == 2), "GROUP"] = "Black women"
    out.loc[hisp & (out["SEX"] == 1), "GROUP"] = "Hispanic men"
    out.loc[hisp & (out["SEX"] == 2), "GROUP"] = "Hispanic women"

    return out


def download_ipums_extract(
    api_key: str,
    samples: list[str],
    extract_dir: Path,
    parquet_path: Path,
    force: bool = False,
) -> Path:
    if parquet_path.exists() and not force:
        print(f"Parquet already exists, skipping download: {parquet_path}")
        return parquet_path

    if IpumsApiClient is None or MicrodataExtract is None or readers is None:
        raise RuntimeError(
            "ipumspy is not installed. Install it with:\n"
            "python -m pip install ipumspy pandas pyarrow"
        )

    extract_dir.mkdir(parents=True, exist_ok=True)

    client = IpumsApiClient(api_key)
    extract = MicrodataExtract(
        collection="usa",
        samples=samples,
        variables=VARIABLES,
        description="Excess White male privilege long-series wage Gini pipeline",
        data_format="csv",
    )

    print("Submitting IPUMS extract...")
    print("Samples:", ", ".join(samples))
    print("Variables:", ", ".join(VARIABLES))
    client.submit_extract(extract)
    print(f"Extract submitted. Extract ID: {extract.extract_id}")
    print("Waiting for extract. This can take a while for the long series.")
    client.wait_for_extract(extract)
    print("Downloading extract...")
    downloaded = client.download_extract(extract, download_dir=extract_dir)

    ddi_path, data_path = find_downloaded_files(downloaded, extract_dir)
    print(f"Reading DDI: {ddi_path}")
    print(f"Reading data: {data_path}")
    ddi = readers.read_ipums_ddi(ddi_path)
    df = readers.read_microdata(ddi, data_path)
    df = add_group_variables(df)

    parquet_path.parent.mkdir(parents=True, exist_ok=True)
    df.to_parquet(parquet_path, index=False)
    df.head(1000).to_csv(parquet_path.with_name(parquet_path.stem + "_preview.csv"), index=False)

    diag_lines = []
    diag_lines.append("IPUMS download diagnostics")
    diag_lines.append("=" * 48)
    diag_lines.append(f"Samples: {', '.join(samples)}")
    diag_lines.append(f"Shape: {df.shape}")
    diag_lines.append("")
    diag_lines.append("Rows by YEAR:")
    diag_lines.append(str(df["YEAR"].value_counts().sort_index()))
    diag_lines.append("")
    diag_lines.append("Group counts by year:")
    diag_lines.append(str(pd.crosstab(df["YEAR"], df["GROUP"], dropna=False)))
    (parquet_path.parent / "download_diagnostics.txt").write_text("\n".join(diag_lines), encoding="utf-8")
    print("\n".join(diag_lines))
    return parquet_path


# ---------------------------------------------------------------------
# Sample preparation and wage adjustment
# ---------------------------------------------------------------------

def prepare_analysis_sample(df: pd.DataFrame) -> pd.DataFrame:
    df = add_group_variables(df)

    required = ["YEAR", "PERWT", "AGE", "GROUP", "EMPSTAT", "UHRSWORK", "WKSWORK2", RAW_WAGE_VAR]
    require_columns(df, required, "analysis sample")

    for col in required + ["EDUC", "STATEFIP", "METRO", "OCC", "IND"]:
        if col in df.columns:
            df[col] = pd.to_numeric(df[col], errors="coerce")

    sample = (
        df["GROUP"].isin(ALL_GROUPS)
        & df["AGE"].between(MIN_AGE, MAX_AGE)
        & df["PERWT"].notna()
        & (df["PERWT"] > 0)
        & df[RAW_WAGE_VAR].notna()
        & (df[RAW_WAGE_VAR] > 0)
    )
    if REQUIRE_EMPLOYED:
        sample = sample & (df["EMPSTAT"] == 1)
    if FULL_TIME_FULL_YEAR:
        sample = sample & (df["UHRSWORK"] >= MIN_USUAL_HOURS) & (df["WKSWORK2"] >= MIN_WKSWORK2_CODE)

    keep_cols = [
        "YEAR", "PERWT", "GROUP", RAW_WAGE_VAR,
        "AGE", "UHRSWORK", "EDUC", "STATEFIP", "METRO", "OCC", "IND",
    ]
    keep_cols = [c for c in keep_cols if c in df.columns]
    d = df.loc[sample, keep_cols].copy()
    d["YEAR"] = d["YEAR"].astype(int)
    d["WEIGHT"] = d["PERWT"].astype(float)
    d["WAGE_RAW"] = d[RAW_WAGE_VAR].astype(float)
    d["GROUP"] = pd.Categorical(d["GROUP"], ALL_GROUPS, ordered=True)
    d["AGE2"] = d["AGE"] ** 2

    if "OCC" in d.columns:
        d["OCC_COARSE"] = np.floor(pd.to_numeric(d["OCC"], errors="coerce") / OCC_DIVISOR)
    if "IND" in d.columns:
        d["IND_COARSE"] = np.floor(pd.to_numeric(d["IND"], errors="coerce") / IND_DIVISOR)

    return d


def weighted_residualized_wage_year(dy: pd.DataFrame) -> np.ndarray:
    y = np.log(dy["WAGE_RAW"].to_numpy(float))
    w = dy["WEIGHT"].to_numpy(float)
    year_mean = np.average(y, weights=w)

    parts = []
    for col in CONTROL_CONTINUOUS:
        if col in dy.columns:
            z = pd.to_numeric(dy[col], errors="coerce").astype(float)
            z = z.fillna(z.median())
            sd = z.std()
            if np.isfinite(sd) and sd > 0:
                z = (z - z.mean()) / sd
            parts.append(pd.DataFrame({col: z.to_numpy(float)}, index=dy.index))

    cat_cols = [c for c in CONTROL_CATEGORICAL if c in dy.columns]
    if cat_cols:
        cats = dy[cat_cols].copy()
        for c in cat_cols:
            cats[c] = cats[c].astype("Int64").astype("string").fillna("missing")
        dum = pd.get_dummies(cats, columns=cat_cols, drop_first=True, dummy_na=False, dtype=float)
        parts.append(dum)

    if not parts:
        return np.exp(np.full(len(dy), year_mean))

    X_df = pd.concat(parts, axis=1)
    X_df.insert(0, "const", 1.0)
    X = X_df.to_numpy(dtype=float)

    sw = np.sqrt(w)
    Xw = X * sw[:, None]
    yw = y * sw

    try:
        beta, *_ = np.linalg.lstsq(Xw, yw, rcond=None)
        resid = y - X @ beta
    except np.linalg.LinAlgError:
        print(f"Warning: lstsq failed in year {int(dy['YEAR'].iloc[0])}. Using demeaned log wages.")
        resid = y - year_mean

    adjusted_log = year_mean + resid
    return np.exp(adjusted_log)


def add_adjusted_wages(d: pd.DataFrame) -> pd.DataFrame:
    out = d.copy()
    out["WAGE_ADJUSTED"] = np.nan
    for year, idx in out.groupby("YEAR").groups.items():
        print(f"Residualizing wages for {int(year)}...")
        adj = weighted_residualized_wage_year(out.loc[idx])
        out.loc[idx, "WAGE_ADJUSTED"] = adj
        gc.collect()
    return out


# ---------------------------------------------------------------------
# Statistical helpers
# ---------------------------------------------------------------------

def weighted_mean_np(x: np.ndarray, w: np.ndarray) -> float:
    mask = np.isfinite(x) & np.isfinite(w) & (w > 0)
    if not np.any(mask):
        return np.nan
    return float(np.sum(x[mask] * w[mask]) / np.sum(w[mask]))


def weighted_quantile_sorted(x_sorted: np.ndarray, w_sorted: np.ndarray, probs: np.ndarray) -> np.ndarray:
    mask = np.isfinite(x_sorted) & np.isfinite(w_sorted) & (w_sorted > 0)
    x = x_sorted[mask]
    w = w_sorted[mask]
    if len(x) == 0:
        return np.full_like(probs, np.nan, dtype=float)
    cw = np.cumsum(w)
    total = cw[-1]
    if total <= 0:
        return np.full_like(probs, np.nan, dtype=float)
    cdf = np.clip((cw - 0.5 * w) / total, 0, 1)
    return np.interp(probs, cdf, x)


def weighted_gini(x: np.ndarray, w: np.ndarray) -> float:
    mask = np.isfinite(x) & np.isfinite(w) & (w > 0) & (x >= 0)
    x = x[mask]
    w = w[mask]
    if len(x) == 0:
        return np.nan
    order = np.argsort(x)
    x = x[order]
    w = w[order]
    W = w.sum()
    mu = np.sum(w * x) / W if W > 0 else np.nan
    if W <= 0 or not np.isfinite(mu) or mu <= 0:
        return np.nan
    cw = np.cumsum(w)
    return float(np.sum(w * x * (2.0 * cw - w - W)) / (W**2 * mu))


def safe_ratio(num: float, den: float) -> float:
    if not np.isfinite(num) or not np.isfinite(den) or den == 0:
        return np.nan
    return float(num / den)


def structural_terms(y_wm: float, y_ww: float, y_mm: float, y_mw: float) -> dict[str, float]:
    ys = np.array([y_wm, y_ww, y_mm, y_mw], dtype=float)
    if np.any(~np.isfinite(ys)) or np.any(ys <= 0):
        return {
            "Y_WM": y_wm, "Y_WW": y_ww, "Y_MM": y_mm, "Y_MW": y_mw,
            "R": np.nan, "g_i": np.nan, "g_p": np.nan,
            "WM0": np.nan, "WM_gap_dollars": np.nan, "WM_gap_share": np.nan,
        }
    additive = y_mm * y_ww
    cumulative = y_mw * y_wm
    wm0 = safe_ratio(additive, y_mw)
    wm_gap = y_wm - wm0 if np.isfinite(wm0) else np.nan
    return {
        "Y_WM": y_wm,
        "Y_WW": y_ww,
        "Y_MM": y_mm,
        "Y_MW": y_mw,
        "R": safe_ratio(cumulative, additive),
        "g_i": safe_ratio(additive - cumulative, additive),
        "g_p": safe_ratio(cumulative - additive, cumulative),
        "WM0": wm0,
        "WM_gap_dollars": wm_gap,
        "WM_gap_share": safe_ratio(wm_gap, y_wm),
    }


def rank_bins(wage: np.ndarray, weight: np.ndarray, n_bins: int) -> np.ndarray:
    if len(wage) == 0:
        return np.array([], dtype=int)
    order = np.argsort(wage)
    ws = weight[order]
    cw = np.cumsum(ws)
    total = cw[-1] if len(cw) else 0
    if total <= 0:
        return np.ones(len(wage), dtype=int)
    ranks = np.clip((cw - 0.5 * ws) / total, 0, 1)
    bins_s = np.minimum(np.floor(ranks * n_bins).astype(int) + 1, n_bins)
    out = np.empty(len(wage), dtype=int)
    out[order] = bins_s
    return out


def ci_table(df: pd.DataFrame, keys: list[str], vals: list[str]) -> pd.DataFrame:
    point = df[df["replicate"] == 0]
    boot = df[df["replicate"] > 0]
    rows = []
    for k, g0 in point.groupby(keys, dropna=False):
        if not isinstance(k, tuple):
            k = (k,)
        row = dict(zip(keys, k))
        gb = boot
        for kk, vv in zip(keys, k):
            gb = gb[gb[kk] == vv]
        for v in vals:
            row[v] = g0[v].iloc[0]
            row[f"{v}_lo"] = gb[v].quantile(CI_LO) if len(gb) else np.nan
            row[f"{v}_hi"] = gb[v].quantile(CI_HI) if len(gb) else np.nan
            row[f"{v}_se"] = gb[v].std() if len(gb) else np.nan
        rows.append(row)
    out = pd.DataFrame(rows)
    if "YEAR" in out.columns:
        out["YEAR"] = out["YEAR"].astype(int)
    return out


# ---------------------------------------------------------------------
# Core analysis
# ---------------------------------------------------------------------

def group_arrays(dy: pd.DataFrame, wage_col: str) -> dict[str, dict[str, np.ndarray]]:
    out: dict[str, dict[str, np.ndarray]] = {}
    for group in ALL_GROUPS:
        g = dy[dy["GROUP"].astype(str) == group]
        wage = g[wage_col].to_numpy(float)
        weight = g["WEIGHT"].to_numpy(float)
        order = np.argsort(wage)
        out[group] = {
            "wage": wage,
            "weight": weight,
            "order": order,
            "wage_sorted": wage[order],
        }
    return out


def boot_weights(arr: dict[str, dict[str, np.ndarray]], rng: np.random.Generator, rep: int) -> dict[str, np.ndarray]:
    out = {}
    for group in ALL_GROUPS:
        base = arr[group]["weight"]
        if rep == 0:
            out[group] = base.copy()
        else:
            out[group] = base * rng.exponential(1.0, len(base))
    return out


def compute_decomposition_rows(
    year: int,
    rep: int,
    wage_mode: str,
    arr: dict[str, dict[str, np.ndarray]],
    wg: dict[str, np.ndarray],
) -> tuple[list[dict[str, object]], list[dict[str, object]]]:
    q_rows: list[dict[str, object]] = []
    s_rows: list[dict[str, object]] = []

    means: dict[str, float] = {}
    qs: dict[str, np.ndarray] = {}
    for group in ALL_GROUPS:
        means[group] = weighted_mean_np(arr[group]["wage"], wg[group])
        qs[group] = weighted_quantile_sorted(arr[group]["wage_sorted"], wg[group][arr[group]["order"]], P_GRID)

    for branch, spec in BRANCHES.items():
        mt = structural_terms(means["White men"], means["White women"], means[spec["men"]], means[spec["women"]])
        gp_list: list[float] = []
        gi_list: list[float] = []
        rr_list: list[float] = []
        dollar_list: list[float] = []
        top_gp_list: list[float] = []

        for i, p in enumerate(P_GRID):
            st = structural_terms(
                qs["White men"][i],
                qs["White women"][i],
                qs[spec["men"]][i],
                qs[spec["women"]][i],
            )
            q_rows.append({
                "YEAR": year,
                "replicate": rep,
                "wage_mode": wage_mode,
                "branch": branch,
                "branch_label": spec["label"],
                "p": float(p),
                **st,
            })
            gp_list.append(st["g_p"])
            gi_list.append(st["g_i"])
            rr_list.append(st["R"])
            dollar_list.append(st["WM_gap_dollars"])
            if p >= 0.75:
                top_gp_list.append(st["g_p"])

        s_rows.append({
            "YEAR": year,
            "replicate": rep,
            "wage_mode": wage_mode,
            "branch": branch,
            "branch_label": spec["label"],
            "mean_g_p": mt["g_p"],
            "mean_g_i": mt["g_i"],
            "mean_R": mt["R"],
            "mean_WM_gap_dollars": mt["WM_gap_dollars"],
            "avg_g_p": float(np.nanmean(gp_list)),
            "avg_g_i": float(np.nanmean(gi_list)),
            "avg_R": float(np.nanmean(rr_list)),
            "avg_WM_gap_dollars": float(np.nanmean(dollar_list)),
            "upper_tail_avg_g_p": float(np.nanmean(top_gp_list)),
        })

    return q_rows, s_rows


def compute_gini_rows(
    year: int,
    rep: int,
    wage_mode: str,
    arr: dict[str, dict[str, np.ndarray]],
    wg: dict[str, np.ndarray],
    n_bins_list: list[int],
) -> list[dict[str, object]]:
    rows: list[dict[str, object]] = []

    bin_cache = {
        n_bins: {g: rank_bins(arr[g]["wage"], wg[g], n_bins) for g in ALL_GROUPS}
        for n_bins in n_bins_list
    }

    for branch, spec in BRANCHES.items():
        branch_groups = ["White men", "White women", spec["men"], spec["women"]]

        for n_bins in n_bins_list:
            bins = bin_cache[n_bins]
            scale_by_bin: dict[int, float] = {}

            for b in range(1, n_bins + 1):
                means: dict[str, float] = {}
                stable = True
                for group in branch_groups:
                    mask = bins[group] == b
                    n_unw = int(np.sum(mask))
                    n_w = float(np.sum(wg[group][mask])) if n_unw else 0.0
                    mu = weighted_mean_np(arr[group]["wage"][mask], wg[group][mask]) if n_unw else np.nan
                    means[group] = mu
                    if n_unw < MIN_UNWEIGHTED_CELL_N or n_w < MIN_WEIGHTED_CELL_N or not np.isfinite(mu) or mu <= 0:
                        stable = False

                wm0 = safe_ratio(means[spec["men"]] * means["White women"], means[spec["women"]])
                scale = safe_ratio(wm0, means["White men"])
                scale_by_bin[b] = scale if stable and np.isfinite(scale) and scale > 0 else 1.0

            wages_actual: list[np.ndarray] = []
            weights: list[np.ndarray] = []
            wages_remove: list[np.ndarray] = []

            removed_mass = 0.0
            non_wm_weight = 0.0

            for group in branch_groups:
                x = arr[group]["wage"]
                w = wg[group]
                cf = x.copy()
                if group == "White men":
                    scales = np.array([scale_by_bin[int(b)] for b in bins[group]], dtype=float)
                    cf = x * scales
                    removed = np.maximum(x - cf, 0.0)
                    removed_mass = float(np.sum(w * removed))
                else:
                    non_wm_weight += float(np.sum(w))

                wages_actual.append(x)
                weights.append(w)
                wages_remove.append(cf)

            transfer = removed_mass / non_wm_weight if non_wm_weight > 0 else 0.0

            wages_redistribute: list[np.ndarray] = []
            for group, x_remove in zip(branch_groups, wages_remove):
                if group == "White men":
                    wages_redistribute.append(x_remove.copy())
                else:
                    wages_redistribute.append(x_remove + transfer)

            x_all = np.concatenate(wages_actual)
            w_all = np.concatenate(weights)
            remove_all = np.concatenate(wages_remove)
            redis_all = np.concatenate(wages_redistribute)

            ga = weighted_gini(x_all, w_all)
            gr = weighted_gini(remove_all, w_all)
            gd = weighted_gini(redis_all, w_all)

            for method, gcf in [("remove", gr), ("redistribute", gd)]:
                rows.append({
                    "YEAR": year,
                    "replicate": rep,
                    "wage_mode": wage_mode,
                    "branch": branch,
                    "branch_label": spec["label"],
                    "counterfactual": method,
                    "N_BINS": int(n_bins),
                    "gini_actual": ga,
                    "gini_cf": gcf,
                    "delta_gini": ga - gcf,
                    "percent_gini_reduction": 100 * (ga - gcf) / ga if ga > 0 else np.nan,
                    "removed_mass_weighted": removed_mass,
                    "transfer_per_non_wm_worker": transfer,
                })

    return rows


def analyze_year(
    dy: pd.DataFrame,
    rng: np.random.Generator,
    bootstrap_reps: int,
    n_bins_list: list[int],
) -> tuple[pd.DataFrame, pd.DataFrame, pd.DataFrame]:
    year = int(dy["YEAR"].iloc[0])
    print(f"Analyzing {year}: {len(dy):,} rows")

    arrays_by_mode = {
        "raw": group_arrays(dy, "WAGE_RAW"),
        "adjusted": group_arrays(dy, "WAGE_ADJUSTED"),
    }

    q_rows: list[dict[str, object]] = []
    s_rows: list[dict[str, object]] = []
    g_rows: list[dict[str, object]] = []

    for wage_mode, arr in arrays_by_mode.items():
        for rep in range(bootstrap_reps + 1):
            if rep == 0 or rep % 25 == 0:
                print(f"  {wage_mode} replicate {rep}/{bootstrap_reps}")
            wg = boot_weights(arr, rng, rep)
            q, s = compute_decomposition_rows(year, rep, wage_mode, arr, wg)
            gg = compute_gini_rows(year, rep, wage_mode, arr, wg, n_bins_list)
            q_rows.extend(q)
            s_rows.extend(s)
            g_rows.extend(gg)

    return pd.DataFrame(q_rows), pd.DataFrame(s_rows), pd.DataFrame(g_rows)


# ---------------------------------------------------------------------
# Figures
# ---------------------------------------------------------------------

def plot_ci_line(
    df: pd.DataFrame,
    x: str,
    y: str,
    group_col: str,
    group_order: list[str],
    labels: dict[str, str],
    xlabel: str,
    ylabel: str,
    title: str,
    path: Path,
    baseline: Optional[float] = None,
) -> None:
    plt.figure(figsize=(9, 6))
    if baseline is not None:
        plt.axhline(baseline, alpha=0.6)
    for gval in group_order:
        g = df[df[group_col] == gval].sort_values(x)
        if g.empty:
            continue
        xv = g[x].astype(float).to_numpy()
        yv = g[y].astype(float).to_numpy()
        lo = g[f"{y}_lo"].astype(float).to_numpy()
        hi = g[f"{y}_hi"].astype(float).to_numpy()
        plt.plot(xv, yv, marker="o", label=labels.get(gval, str(gval)))
        plt.fill_between(xv, lo, hi, alpha=0.18)
    plt.xlabel(xlabel)
    plt.ylabel(ylabel)
    maybe_title(title)
    plt.legend()
    plt.grid(True, alpha=0.25)
    save_plot(path)


def make_tree_png(fig_dir: Path, branch: str) -> None:
    if branch == "Black":
        bottom_left = "Black women"
        top_left = "Black men"
        bottom_right = "White women"
        top_right = "White men"
        filename = "black_white_privilege_tree_clean.png"
    else:
        bottom_left = "Hispanic women"
        top_left = "Hispanic men"
        bottom_right = "White women"
        top_right = "White men"
        filename = "hispanic_white_privilege_tree_clean.png"

    fig, ax = plt.subplots(figsize=(8.0, 3.1))
    ax.axis("off")
    pts = {
        "root": (0.1, 0.5),
        "top_split": (0.43, 0.78),
        "bot_split": (0.43, 0.22),
        "tl": (0.78, 0.85),
        "tr": (0.78, 0.64),
        "bl": (0.78, 0.36),
        "br": (0.78, 0.15),
    }
    for a, b in [("root", "top_split"), ("root", "bot_split"), ("top_split", "tl"), ("top_split", "tr"), ("bot_split", "bl"), ("bot_split", "br")]:
        ax.plot([pts[a][0], pts[b][0]], [pts[a][1], pts[b][1]], linewidth=1.2)
    ax.text(pts["tl"][0], pts["tl"][1], top_left, ha="center", va="center", fontsize=12)
    ax.text(pts["tr"][0], pts["tr"][1], top_right, ha="center", va="center", fontsize=12)
    ax.text(pts["bl"][0], pts["bl"][1], bottom_right, ha="center", va="center", fontsize=12)
    ax.text(pts["br"][0], pts["br"][1], bottom_left, ha="center", va="center", fontsize=12)
    ax.set_xlim(0, 1)
    ax.set_ylim(0, 1)
    fig.savefig(fig_dir / filename, dpi=300, bbox_inches="tight", transparent=True)
    plt.close(fig)


def make_figures(qci: pd.DataFrame, sci: pd.DataFrame, gci: pd.DataFrame, fig_dir: Path) -> None:
    fig_dir.mkdir(parents=True, exist_ok=True)
    labels = {"Black": "Black/White", "Hispanic": "Hispanic/White"}
    branch_order = ["Black", "Hispanic"]

    for branch in branch_order:
        make_tree_png(fig_dir, branch)

    latest = int(qci["YEAR"].max())

    # Raw decomposition
    raw_s = sci[sci["wage_mode"] == "raw"]
    plot_ci_line(
        raw_s, "YEAR", "avg_g_p", "branch", branch_order, labels,
        "Year", r"Average $g_p^{WM}$", "Average excessive White male privilege",
        fig_dir / "fig_01_average_excess_wm_privilege_raw_ci.png", baseline=0.0,
    )

    raw_q_latest = qci[(qci["wage_mode"] == "raw") & (qci["YEAR"] == latest)]
    plot_ci_line(
        raw_q_latest, "p", "g_p", "branch", branch_order, labels,
        "Within-group quantile", r"$g_p^{WM}$", f"Excessive White male privilege by quantile, {latest}",
        fig_dir / "fig_02_latest_excess_wm_privilege_by_quantile_raw_ci.png", baseline=0.0,
    )
    plot_ci_line(
        raw_q_latest, "p", "R", "branch", branch_order, labels,
        "Within-group quantile", "Ratio-of-ratios", f"Ratio-of-ratios by quantile, {latest}",
        fig_dir / "fig_03_latest_ratio_of_ratios_raw_ci.png", baseline=1.0,
    )
    plot_ci_line(
        raw_q_latest, "p", "WM_gap_dollars", "branch", branch_order, labels,
        "Within-group quantile", "Weekly wage dollars", f"White male excess wage premium, {latest}",
        fig_dir / "fig_04_latest_wm_excess_dollars_raw_ci.png", baseline=0.0,
    )
    plot_ci_line(
        raw_s, "YEAR", "avg_WM_gap_dollars", "branch", branch_order, labels,
        "Year", "Nominal weekly wage dollars", "Average White male excess wage premium",
        fig_dir / "fig_05_average_wm_excess_dollars_raw_ci.png", baseline=0.0,
    )

    # Raw Gini, baseline bins
    raw_g = gci[
        (gci["wage_mode"] == "raw")
        & (gci["N_BINS"] == BASELINE_N_BINS)
        & (gci["counterfactual"] == "remove")
    ]
    plot_ci_line(
        raw_g, "YEAR", "delta_gini", "branch", branch_order, labels,
        "Year", "Actual Gini minus counterfactual Gini", "Gini reduction from removing White male excess premium",
        fig_dir / "fig_06_gini_reduction_remove_raw_ci.png", baseline=0.0,
    )
    plot_ci_line(
        raw_g, "YEAR", "percent_gini_reduction", "branch", branch_order, labels,
        "Year", "Percent of actual Gini", "Percent Gini reduction from removing White male excess premium",
        fig_dir / "fig_07_percent_gini_reduction_remove_raw_ci.png", baseline=0.0,
    )

    # Raw remove vs redistribute. Use branch plus counterfactual as line groups.
    raw_gr = gci[(gci["wage_mode"] == "raw") & (gci["N_BINS"] == BASELINE_N_BINS)].copy()
    raw_gr["series"] = raw_gr["branch_label"] + ", " + raw_gr["counterfactual"]
    series_order = [
        "Black/White, remove", "Black/White, redistribute",
        "Hispanic/White, remove", "Hispanic/White, redistribute",
    ]
    series_labels = {s: s for s in series_order}
    plot_ci_line(
        raw_gr, "YEAR", "percent_gini_reduction", "series", series_order, series_labels,
        "Year", "Percent of actual Gini", "Gini reductions from removal and redistribution",
        fig_dir / "fig_08_percent_gini_reduction_remove_vs_redistribute_raw_ci.png", baseline=0.0,
    )

    # Adjusted decomposition and Gini
    adj_s = sci[sci["wage_mode"] == "adjusted"]
    plot_ci_line(
        adj_s, "YEAR", "avg_g_p", "branch", branch_order, labels,
        "Year", r"Average adjusted $g_p^{WM}$", "Adjusted excessive White male privilege",
        fig_dir / "fig_09_average_excess_wm_privilege_adjusted_ci.png", baseline=0.0,
    )

    adj_q_latest = qci[(qci["wage_mode"] == "adjusted") & (qci["YEAR"] == latest)]
    plot_ci_line(
        adj_q_latest, "p", "g_p", "branch", branch_order, labels,
        "Within-group quantile", r"Adjusted $g_p^{WM}$", f"Adjusted excessive White male privilege by quantile, {latest}",
        fig_dir / "fig_10_latest_excess_wm_privilege_by_quantile_adjusted_ci.png", baseline=0.0,
    )
    plot_ci_line(
        adj_q_latest, "p", "R", "branch", branch_order, labels,
        "Within-group quantile", "Ratio-of-ratios", f"Adjusted ratio-of-ratios by quantile, {latest}",
        fig_dir / "fig_11_latest_ratio_of_ratios_adjusted_ci.png", baseline=1.0,
    )

    adj_g = gci[
        (gci["wage_mode"] == "adjusted")
        & (gci["N_BINS"] == BASELINE_N_BINS)
        & (gci["counterfactual"] == "remove")
    ]
    plot_ci_line(
        adj_g, "YEAR", "percent_gini_reduction", "branch", branch_order, labels,
        "Year", "Percent of adjusted Gini", "Adjusted Gini reduction from removing White male excess premium",
        fig_dir / "fig_12_percent_gini_reduction_remove_adjusted_ci.png", baseline=0.0,
    )

    adj_gr = gci[(gci["wage_mode"] == "adjusted") & (gci["N_BINS"] == BASELINE_N_BINS)].copy()
    adj_gr["series"] = adj_gr["branch_label"] + ", " + adj_gr["counterfactual"]
    plot_ci_line(
        adj_gr, "YEAR", "percent_gini_reduction", "series", series_order, series_labels,
        "Year", "Percent of adjusted Gini", "Adjusted Gini reductions from removal and redistribution",
        fig_dir / "fig_13_percent_gini_reduction_remove_vs_redistribute_adjusted_ci.png", baseline=0.0,
    )

    # Appendix sensitivity, latest year only, levels rather than percent.
    for wage_mode, fname in [
        ("raw", "fig_a01_raw_gini_sensitivity_latest_year_ci.png"),
        ("adjusted", "fig_a02_adjusted_gini_sensitivity_latest_year_ci.png"),
    ]:
        sens = gci[
            (gci["wage_mode"] == wage_mode)
            & (gci["YEAR"] == latest)
        ].copy()
        sens["series"] = sens["branch_label"] + ", " + sens["counterfactual"]
        plot_ci_line(
            sens, "N_BINS", "delta_gini", "series", series_order, series_labels,
            "Number of within-group rank bins", "Actual Gini minus counterfactual Gini",
            f"{wage_mode.capitalize()} Gini sensitivity, {latest}", fig_dir / fname, baseline=0.0,
        )


# ---------------------------------------------------------------------
# Main execution
# ---------------------------------------------------------------------

def run_analysis(parquet_path: Path, out_dir: Path, bootstrap_reps: int, seed: int) -> None:
    fig_dir = out_dir / "figures"
    tab_dir = out_dir / "tables"
    fig_dir.mkdir(parents=True, exist_ok=True)
    tab_dir.mkdir(parents=True, exist_ok=True)

    print(f"Reading parquet: {parquet_path}")
    df = pd.read_parquet(parquet_path)
    d = prepare_analysis_sample(df)
    del df
    gc.collect()

    print(f"Analysis sample rows: {len(d):,}")
    print("Rows by year:")
    print(d["YEAR"].value_counts().sort_index())
    print("Rows by year and group:")
    print(pd.crosstab(d["YEAR"], d["GROUP"]))

    d = add_adjusted_wages(d)

    n_bins_list = sorted(set(SENSITIVITY_BINS + [BASELINE_N_BINS]))
    rng = np.random.default_rng(seed)

    q_parts = []
    s_parts = []
    g_parts = []

    for year, dy in d.groupby("YEAR", sort=True):
        q, s, gg = analyze_year(dy.copy(), rng, bootstrap_reps, n_bins_list)
        q.to_parquet(tab_dir / f"quantile_replicates_{int(year)}.parquet", index=False)
        s.to_parquet(tab_dir / f"summary_replicates_{int(year)}.parquet", index=False)
        gg.to_parquet(tab_dir / f"gini_replicates_{int(year)}.parquet", index=False)
        q_parts.append(q)
        s_parts.append(s)
        g_parts.append(gg)
        gc.collect()

    qrep = pd.concat(q_parts, ignore_index=True)
    srep = pd.concat(s_parts, ignore_index=True)
    grep = pd.concat(g_parts, ignore_index=True)

    qci = ci_table(
        qrep,
        ["YEAR", "wage_mode", "branch", "branch_label", "p"],
        ["R", "g_i", "g_p", "WM0", "WM_gap_dollars", "WM_gap_share", "Y_WM", "Y_WW", "Y_MM", "Y_MW"],
    )
    sci = ci_table(
        srep,
        ["YEAR", "wage_mode", "branch", "branch_label"],
        [
            "mean_g_p", "mean_g_i", "mean_R", "mean_WM_gap_dollars",
            "avg_g_p", "avg_g_i", "avg_R", "avg_WM_gap_dollars", "upper_tail_avg_g_p",
        ],
    )
    gci = ci_table(
        grep,
        ["YEAR", "wage_mode", "branch", "branch_label", "counterfactual", "N_BINS"],
        ["gini_actual", "gini_cf", "delta_gini", "percent_gini_reduction", "removed_mass_weighted", "transfer_per_non_wm_worker"],
    )

    qrep.to_parquet(tab_dir / "quantile_replicates_all_years.parquet", index=False)
    srep.to_parquet(tab_dir / "summary_replicates_all_years.parquet", index=False)
    grep.to_parquet(tab_dir / "gini_replicates_all_years.parquet", index=False)

    qci.to_csv(tab_dir / "quantile_estimates_with_bootstrap_ci.csv", index=False)
    sci.to_csv(tab_dir / "summary_estimates_with_bootstrap_ci.csv", index=False)
    gci.to_csv(tab_dir / "gini_estimates_with_bootstrap_ci.csv", index=False)

    make_figures(qci, sci, gci, fig_dir)

    lines = []
    lines.append("Excess White male privilege pipeline diagnostics")
    lines.append("=" * 60)
    lines.append(f"Input parquet: {parquet_path}")
    lines.append(f"Output directory: {out_dir}")
    lines.append(f"Analysis rows: {len(d):,}")
    lines.append(f"Years: {', '.join(str(int(y)) for y in sorted(d['YEAR'].unique()))}")
    lines.append(f"Bootstrap reps: {bootstrap_reps}")
    lines.append("Bootstrap: Exponential(1) multiplier weights within year")
    lines.append(f"Quantile grid: {', '.join(str(float(p)) for p in P_GRID)}")
    lines.append(f"Baseline Gini bins: {BASELINE_N_BINS}")
    lines.append(f"Sensitivity bins: {', '.join(str(b) for b in n_bins_list)}")
    lines.append("")
    lines.append("Sample restrictions:")
    lines.append(f"Ages {MIN_AGE} to {MAX_AGE}")
    lines.append(f"Employed only: {REQUIRE_EMPLOYED}")
    lines.append(f"Full-time full-year: {FULL_TIME_FULL_YEAR}")
    lines.append(f"Minimum usual hours: {MIN_USUAL_HOURS}")
    lines.append(f"Minimum WKSWORK2 code: {MIN_WKSWORK2_CODE}")
    lines.append("")
    lines.append("Wage adjustment:")
    lines.append("Log weekly wages are residualized separately by year.")
    lines.append("Controls: age, age squared, usual hours, education, state, metro, coarse occupation, coarse industry.")
    lines.append("Group indicators are not included in the adjustment.")
    lines.append("")
    lines.append("Rows by year and group:")
    lines.append(str(pd.crosstab(d["YEAR"], d["GROUP"])))
    lines.append("")
    lines.append("Summary estimates:")
    lines.append(sci.to_string(index=False))
    lines.append("")
    lines.append("Gini estimates:")
    baseline_gci = gci[gci["N_BINS"] == BASELINE_N_BINS]
    lines.append(baseline_gci.to_string(index=False))

    (out_dir / "diagnostics.txt").write_text("\n".join(lines), encoding="utf-8")
    print("\n".join(lines[:40]))
    print(f"Done. Results are in: {out_dir}")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Download IPUMS USA data and run the excessive White male privilege analysis.",
        formatter_class=argparse.RawTextHelpFormatter,
    )
    parser.add_argument("--api-key", default=None, help="IPUMS API key. If omitted, uses IPUMS_API_KEY environment variable.")
    parser.add_argument("--samples", default=None, help="Comma-separated IPUMS sample IDs. Default uses 1980, 1990, 2000, and ACS 2005-2024.")
    parser.add_argument("--extract-dir", default="ipums_white_male_privilege_extract", help="Directory for downloaded IPUMS files.")
    parser.add_argument("--parquet", default="ipums_white_male_privilege_extract/ipums_white_male_privilege_long_series.parquet", help="Parquet file path.")
    parser.add_argument("--out-dir", default="ipums_white_male_privilege_pipeline_results", help="Analysis output directory.")
    parser.add_argument("--download-only", action="store_true", help="Only download and build parquet. Do not analyze.")
    parser.add_argument("--analyze-only", action="store_true", help="Skip download and analyze an existing parquet.")
    parser.add_argument("--force-download", action="store_true", help="Submit and download a new extract even if the parquet exists.")
    parser.add_argument("--bootstrap-reps", type=int, default=200, help="Number of bootstrap replicates. Use 20 for a fast test.")
    parser.add_argument("--seed", type=int, default=20260614, help="Random seed for bootstrap multipliers.")
    args = parser.parse_args()

    extract_dir = Path(args.extract_dir)
    parquet_path = Path(args.parquet)
    out_dir = Path(args.out_dir)
    samples = parse_sample_string(args.samples)

    try:
        if args.analyze_only:
            if not parquet_path.exists():
                raise FileNotFoundError(f"Parquet not found: {parquet_path}")
        else:
            key = args.api_key or os.environ.get(API_KEY_ENVVAR)
            if not key:
                raise RuntimeError(
                    "No IPUMS API key found. Either run\n"
                    "set IPUMS_API_KEY=your_key_here\n"
                    "or pass --api-key your_key_here."
                )
            parquet_path = download_ipums_extract(key, samples, extract_dir, parquet_path, force=args.force_download)

        if args.download_only:
            print("Download-only run finished.")
            return

        run_analysis(parquet_path, out_dir, bootstrap_reps=args.bootstrap_reps, seed=args.seed)

    except Exception as exc:
        print("Something went wrong.")
        print(type(exc).__name__)
        print(exc)
        print("\nCommon fixes:")
        print("1. Install dependencies: python -m pip install ipumspy pandas numpy matplotlib pyarrow")
        print("2. Check the IPUMS API key.")
        print("3. If a sample is rejected, pass a shorter list with --samples or edit DEFAULT_SAMPLES.")
        print("4. If a variable is rejected, remove it from VARIABLES near the top of the script.")
        print("5. For a fast test, use --bootstrap-reps 20.")
        sys.exit(1)


if __name__ == "__main__":
    main()

function finite_extrema(vals)
    good = [Float64(v) for v in vals if v !== missing && isfinite(Float64(v))]
    isempty(good) && return (0.0, 1.0)
    lo, hi = minimum(good), maximum(good)
    if lo == hi
        pad = max(abs(lo) * 0.1, 1.0)
        return (lo - pad, hi + pad)
    end
    pad = 0.08 * (hi - lo)
    return (lo - pad, hi + pad)
end

function nice_ticks(lo::Float64, hi::Float64, n::Int=5)
    span = hi - lo
    (!isfinite(span) || span <= 0) && return [lo, hi]
    raw = span / max(n - 1, 1)
    mag = 10.0 ^ floor(log10(raw))
    step = mag * first([s for s in (1.0, 2.0, 5.0, 10.0) if s * mag >= raw])
    start = ceil(lo / step) * step
    stop = floor(hi / step) * step
    ticks = collect(start:step:stop)
    isempty(ticks) ? [lo, hi] : ticks
end

function fmt_tick(x::Float64)
    ax = abs(x)
    if ax >= 100
        return @sprintf("%.0f", x)
    elseif ax >= 10
        return @sprintf("%.1f", x)
    else
        return @sprintf("%.2f", x)
    end
end

function points_string(xs::Vector{Float64}, ys::Vector{Float64})
    return join([@sprintf("%.2f,%.2f", x, y) for (x, y) in zip(xs, ys)], " ")
end

function plot_ci_svg(df::DataFrame, x::Symbol, y::Symbol, group_col::Symbol,
        group_order::Vector{String}, labels::Dict{String,String}, xlabel::String,
        ylabel::String, path::String; baseline::Union{Nothing,Float64}=nothing)
    width, height = 1050.0, 700.0
    left, right, top, bottom = 105.0, 260.0, 45.0, 95.0
    plot_w, plot_h = width - left - right, height - top - bottom
    colors = ["#1f77b4", "#d62728", "#2ca02c", "#9467bd", "#ff7f0e", "#17becf"]

    ylo_sym = Symbol(string(y), "_lo")
    yhi_sym = Symbol(string(y), "_hi")
    xvals = Float64[]
    yvals = Float64[]
    for row in eachrow(df)
        row[x] !== missing && isfinite(Float64(row[x])) && push!(xvals, Float64(row[x]))
        for col in (y, ylo_sym, yhi_sym)
            has_column(df, col) && row[col] !== missing && isfinite(Float64(row[col])) && push!(yvals, Float64(row[col]))
        end
    end
    baseline !== nothing && push!(yvals, baseline)
    xmin, xmax = finite_extrema(xvals)
    ymin, ymax = finite_extrema(yvals)
    xscale(v) = left + (Float64(v) - xmin) / (xmax - xmin) * plot_w
    yscale(v) = top + (ymax - Float64(v)) / (ymax - ymin) * plot_h

    open(path, "w") do io
        println(io, """<svg xmlns="http://www.w3.org/2000/svg" width="$(Int(width))" height="$(Int(height))" viewBox="0 0 $(Int(width)) $(Int(height))">""")
        println(io, """<rect width="100%" height="100%" fill="white"/>""")
        println(io, """<style>text{font-family:Arial,Helvetica,sans-serif;font-size:16px;fill:#222}.small{font-size:13px}.axis{stroke:#222;stroke-width:1.2}.grid{stroke:#d8d8d8;stroke-width:1}.line{fill:none;stroke-width:3}.band{opacity:.18}.dot{stroke:white;stroke-width:1.5}</style>""")
        for t in nice_ticks(ymin, ymax)
            yy = yscale(t)
            println(io, @sprintf("""<line class="grid" x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f"/>""", left, yy, left + plot_w, yy))
            println(io, @sprintf("""<text class="small" x="%.2f" y="%.2f" text-anchor="end" dominant-baseline="middle">%s</text>""", left - 10, yy, svg_escape(fmt_tick(t))))
        end
        for t in nice_ticks(xmin, xmax)
            xx = xscale(t)
            println(io, @sprintf("""<line class="grid" x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f"/>""", xx, top, xx, top + plot_h))
            println(io, @sprintf("""<text class="small" x="%.2f" y="%.2f" text-anchor="middle">%s</text>""", xx, top + plot_h + 28, svg_escape(fmt_tick(t))))
        end
        baseline !== nothing && println(io, @sprintf("""<line x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f" stroke="#555" stroke-width="1.5" stroke-dasharray="6 5"/>""", left, yscale(baseline), left + plot_w, yscale(baseline)))
        println(io, @sprintf("""<line class="axis" x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f"/><line class="axis" x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f"/>""", left, top + plot_h, left + plot_w, top + plot_h, left, top, left, top + plot_h))
        println(io, @sprintf("""<text x="%.2f" y="%.2f" text-anchor="middle">%s</text>""", left + plot_w / 2, height - 28, svg_escape(xlabel)))
        println(io, @sprintf("""<text transform="translate(28 %.2f) rotate(-90)" text-anchor="middle">%s</text>""", top + plot_h / 2, svg_escape(ylabel)))

        for (idx, gval) in enumerate(group_order)
            has_column(df, group_col) || continue
            g = sort(df[df[!, group_col] .== gval, :], x)
            nrow(g) == 0 && continue
            xv = Float64.(g[!, x])
            yv = Float64.(g[!, y])
            ok = isfinite.(xv) .& isfinite.(yv)
            xv, yv = xv[ok], yv[ok]
            isempty(xv) && continue
            color = colors[mod1(idx, length(colors))]
            px = xscale.(xv); py = yscale.(yv)
            if has_column(g, ylo_sym) && has_column(g, yhi_sym)
                lo = Float64.(g[ok, ylo_sym]); hi = Float64.(g[ok, yhi_sym])
                band_x = vcat(px, reverse(px))
                band_y = vcat(yscale.(lo), reverse(yscale.(hi)))
                println(io, """<polygon class="band" fill="$color" points="$(points_string(band_x, band_y))"/>""")
            end
            println(io, """<polyline class="line" stroke="$color" points="$(points_string(px, py))"/>""")
            for (xx, yy) in zip(px, py)
                println(io, @sprintf("""<circle class="dot" cx="%.2f" cy="%.2f" r="4.2" fill="%s"/>""", xx, yy, color))
            end
            ly = top + 28 + (idx - 1) * 28
            println(io, @sprintf("""<line x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f" stroke="%s" stroke-width="3"/>""", left + plot_w + 42, ly, left + plot_w + 72, ly, color))
            println(io, @sprintf("""<text class="small" x="%.2f" y="%.2f" dominant-baseline="middle">%s</text>""", left + plot_w + 82, ly, svg_escape(get(labels, gval, gval))))
        end
        println(io, "</svg>")
    end
end

function make_tree_svg(fig_dir::String, branch::String)
    if branch == "Black"
        bottom_left, top_left, bottom_right, top_right = "Black women", "Black men", "White women", "White men"
        filename = "black_white_privilege_tree_clean.svg"
    else
        bottom_left, top_left, bottom_right, top_right = "Hispanic women", "Hispanic men", "White women", "White men"
        filename = "hispanic_white_privilege_tree_clean.svg"
    end
    pts = Dict("root" => (80, 155), "top_split" => (345, 70), "bot_split" => (345, 240),
        "tl" => (625, 48), "tr" => (625, 112), "bl" => (625, 198), "br" => (625, 262))
    open(joinpath(fig_dir, filename), "w") do io
        println(io, """<svg xmlns="http://www.w3.org/2000/svg" width="760" height="310" viewBox="0 0 760 310">""")
        println(io, """<style>text{font-family:Arial,Helvetica,sans-serif;font-size:22px;fill:#222}line{stroke:#222;stroke-width:2}</style>""")
        for (a, b) in [("root", "top_split"), ("root", "bot_split"), ("top_split", "tl"), ("top_split", "tr"), ("bot_split", "bl"), ("bot_split", "br")]
            println(io, """<line x1="$(pts[a][1])" y1="$(pts[a][2])" x2="$(pts[b][1])" y2="$(pts[b][2])"/>""")
        end
        for (label, p) in [(top_left, pts["tl"]), (top_right, pts["tr"]), (bottom_right, pts["bl"]), (bottom_left, pts["br"])]
            println(io, """<text x="$(p[1])" y="$(p[2])" text-anchor="middle" dominant-baseline="middle">$(svg_escape(label))</text>""")
        end
        println(io, "</svg>")
    end
end

function make_figures(qci::DataFrame, sci::DataFrame, gci::DataFrame, fig_dir::String)
    ensure_dir(fig_dir)
    labels = Dict("Black" => "Black/White", "Hispanic" => "Hispanic/White")
    branch_order = ["Black", "Hispanic"]
    for branch in branch_order
        make_tree_svg(fig_dir, branch)
    end
    latest = maximum(Int.(qci.YEAR))

    raw_s = sci[sci.wage_mode .== "raw", :]
    plot_ci_svg(raw_s, :YEAR, :avg_g_p, :branch, branch_order, labels, "Year", "Average g_p^WM",
        joinpath(fig_dir, "fig_01_average_excess_wm_privilege_raw_ci.svg"); baseline=0.0)
    raw_q_latest = qci[(qci.wage_mode .== "raw") .& (qci.YEAR .== latest), :]
    plot_ci_svg(raw_q_latest, :p, :g_p, :branch, branch_order, labels, "Within-group quantile", "g_p^WM",
        joinpath(fig_dir, "fig_02_latest_excess_wm_privilege_by_quantile_raw_ci.svg"); baseline=0.0)
    plot_ci_svg(raw_q_latest, :p, :R, :branch, branch_order, labels, "Within-group quantile", "Ratio-of-ratios",
        joinpath(fig_dir, "fig_03_latest_ratio_of_ratios_raw_ci.svg"); baseline=1.0)
    plot_ci_svg(raw_q_latest, :p, :WM_gap_dollars, :branch, branch_order, labels, "Within-group quantile", "Weekly wage dollars",
        joinpath(fig_dir, "fig_04_latest_wm_excess_dollars_raw_ci.svg"); baseline=0.0)
    plot_ci_svg(raw_s, :YEAR, :avg_WM_gap_dollars, :branch, branch_order, labels, "Year", "Nominal weekly wage dollars",
        joinpath(fig_dir, "fig_05_average_wm_excess_dollars_raw_ci.svg"); baseline=0.0)

    raw_g = gci[(gci.wage_mode .== "raw") .& (gci.N_BINS .== BASELINE_N_BINS) .& (gci.counterfactual .== "remove"), :]
    plot_ci_svg(raw_g, :YEAR, :delta_gini, :branch, branch_order, labels, "Year", "Actual Gini minus counterfactual Gini",
        joinpath(fig_dir, "fig_06_gini_reduction_remove_raw_ci.svg"); baseline=0.0)
    plot_ci_svg(raw_g, :YEAR, :percent_gini_reduction, :branch, branch_order, labels, "Year", "Percent of actual Gini",
        joinpath(fig_dir, "fig_07_percent_gini_reduction_remove_raw_ci.svg"); baseline=0.0)

    series_order = ["Black/White, remove", "Black/White, redistribute", "Hispanic/White, remove", "Hispanic/White, redistribute"]
    series_labels = Dict(s => s for s in series_order)
    raw_gr = copy(gci[(gci.wage_mode .== "raw") .& (gci.N_BINS .== BASELINE_N_BINS), :])
    raw_gr.series = raw_gr.branch_label .* ", " .* raw_gr.counterfactual
    plot_ci_svg(raw_gr, :YEAR, :percent_gini_reduction, :series, series_order, series_labels, "Year", "Percent of actual Gini",
        joinpath(fig_dir, "fig_08_percent_gini_reduction_remove_vs_redistribute_raw_ci.svg"); baseline=0.0)

    adj_s = sci[sci.wage_mode .== "adjusted", :]
    plot_ci_svg(adj_s, :YEAR, :avg_g_p, :branch, branch_order, labels, "Year", "Average adjusted g_p^WM",
        joinpath(fig_dir, "fig_09_average_excess_wm_privilege_adjusted_ci.svg"); baseline=0.0)
    adj_q_latest = qci[(qci.wage_mode .== "adjusted") .& (qci.YEAR .== latest), :]
    plot_ci_svg(adj_q_latest, :p, :g_p, :branch, branch_order, labels, "Within-group quantile", "Adjusted g_p^WM",
        joinpath(fig_dir, "fig_10_latest_excess_wm_privilege_by_quantile_adjusted_ci.svg"); baseline=0.0)
    plot_ci_svg(adj_q_latest, :p, :R, :branch, branch_order, labels, "Within-group quantile", "Ratio-of-ratios",
        joinpath(fig_dir, "fig_11_latest_ratio_of_ratios_adjusted_ci.svg"); baseline=1.0)
    adj_g = gci[(gci.wage_mode .== "adjusted") .& (gci.N_BINS .== BASELINE_N_BINS) .& (gci.counterfactual .== "remove"), :]
    plot_ci_svg(adj_g, :YEAR, :percent_gini_reduction, :branch, branch_order, labels, "Year", "Percent of adjusted Gini",
        joinpath(fig_dir, "fig_12_percent_gini_reduction_remove_adjusted_ci.svg"); baseline=0.0)
    adj_gr = copy(gci[(gci.wage_mode .== "adjusted") .& (gci.N_BINS .== BASELINE_N_BINS), :])
    adj_gr.series = adj_gr.branch_label .* ", " .* adj_gr.counterfactual
    plot_ci_svg(adj_gr, :YEAR, :percent_gini_reduction, :series, series_order, series_labels, "Year", "Percent of adjusted Gini",
        joinpath(fig_dir, "fig_13_percent_gini_reduction_remove_vs_redistribute_adjusted_ci.svg"); baseline=0.0)

    for (wage_mode, fname) in [("raw", "fig_a01_raw_gini_sensitivity_latest_year_ci.svg"),
            ("adjusted", "fig_a02_adjusted_gini_sensitivity_latest_year_ci.svg")]
        sens = copy(gci[(gci.wage_mode .== wage_mode) .& (gci.YEAR .== latest), :])
        sens.series = sens.branch_label .* ", " .* sens.counterfactual
        plot_ci_svg(sens, :N_BINS, :delta_gini, :series, series_order, series_labels,
            "Number of within-group rank bins", "Actual Gini minus counterfactual Gini",
            joinpath(fig_dir, fname); baseline=0.0)
    end
end

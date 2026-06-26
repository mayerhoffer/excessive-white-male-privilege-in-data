function ensure_dir(path::AbstractString)
    mkpath(path)
    return path
end

has_column(df::DataFrame, col) = String(col) in names(df)
colsym(col) = Symbol(String(col))

function require_columns(df::DataFrame, cols::Vector{String}, context::String)
    missing = [c for c in cols if !has_column(df, c)]
    isempty(missing) || error("Missing columns for $context: $(join(missing, ", "))")
end

function to_float(x)
    if x === missing || x === nothing
        return NaN
    end
    try
        return Float64(x)
    catch
        y = tryparse(Float64, string(x))
        return y === nothing ? NaN : y
    end
end

finite_positive(x) = isfinite(x) && x > 0

function normalize_names!(df::DataFrame)
    rename!(df, Dict(n => Symbol(uppercase(String(n))) for n in names(df)))
    return df
end

function make_weekly_wage!(df::DataFrame)
    normalize_names!(df)
    if has_column(df, RAW_WAGE_VAR)
        return df
    end
    require_columns(df, ["INCWAGE", "WKSWORK2"], "weekly wage construction")
    weeks = Dict(1.0 => 7.0, 2.0 => 20.0, 3.0 => 33.0, 4.0 => 43.5, 5.0 => 48.5, 6.0 => 52.0)
    inc = to_float.(df.INCWAGE)
    wk = to_float.(df.WKSWORK2)
    df[!, Symbol("WEEKS_WORKED_MID")] = [get(weeks, v, NaN) for v in wk]
    df[!, Symbol(RAW_WAGE_VAR)] = inc ./ df.WEEKS_WORKED_MID
    return df
end

function add_group_variables!(df::DataFrame)
    make_weekly_wage!(df)
    require_columns(df, ["HISPAN", "RACE", "SEX"], "group construction")
    hispan = to_float.(df.HISPAN)
    race = to_float.(df.RACE)
    sex = to_float.(df.SEX)
    groups = Vector{Union{Missing,String}}(missing, nrow(df))
    for i in eachindex(groups)
        non_hisp = hispan[i] == 0
        if non_hisp && race[i] == 1 && sex[i] == 1
            groups[i] = "White men"
        elseif non_hisp && race[i] == 1 && sex[i] == 2
            groups[i] = "White women"
        elseif non_hisp && race[i] == 2 && sex[i] == 1
            groups[i] = "Black men"
        elseif non_hisp && race[i] == 2 && sex[i] == 2
            groups[i] = "Black women"
        elseif !non_hisp && sex[i] == 1
            groups[i] = "Hispanic men"
        elseif !non_hisp && sex[i] == 2
            groups[i] = "Hispanic women"
        end
    end
    df.GROUP = groups
    return df
end

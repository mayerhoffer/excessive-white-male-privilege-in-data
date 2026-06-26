function read_pipeline_csv(path::String)::DataFrame
    @info "Reading CSV" path=path
    needed = [
        "YEAR", "PERWT", "AGE", "SEX", "RACE", "HISPAN", "EMPSTAT", "UHRSWORK",
        "WKSWORK2", "INCWAGE", "EDUC", "STATEFIP", "METRO", "OCC", "IND",
        RAW_WAGE_VAR,
    ]
    header = open(path) do io
        stream = endswith(lowercase(path), ".gz") ? GzipDecompressorStream(io) : io
        line = readline(stream)
        stream !== io && close(stream)
        [strip(replace(x, "\"" => "")) for x in split(line, ",")]
    end
    selected = [c for c in needed if c in header]
    df = CSV.read(path, DataFrame; select=selected, missingstring=["", "NA", "NaN"], silencewarnings=true)
    add_group_variables!(df)
    return df
end

function prepare_analysis_sample(df::DataFrame)::DataFrame
    add_group_variables!(df)
    required = ["YEAR", "PERWT", "AGE", "GROUP", "EMPSTAT", "UHRSWORK", "WKSWORK2", RAW_WAGE_VAR]
    require_columns(df, required, "analysis sample")

    keep = trues(nrow(df))
    year = to_float.(df.YEAR)
    perwt = to_float.(df.PERWT)
    age = to_float.(df.AGE)
    emp = to_float.(df.EMPSTAT)
    hrs = to_float.(df.UHRSWORK)
    weeks = to_float.(df.WKSWORK2)
    wage = to_float.(df[!, Symbol(RAW_WAGE_VAR)])

    for i in eachindex(keep)
        g = df.GROUP[i]
        keep[i] = !(g === missing) &&
            String(g) in ALL_GROUPS &&
            MIN_AGE <= age[i] <= MAX_AGE &&
            finite_positive(perwt[i]) &&
            finite_positive(wage[i])
        if keep[i] && REQUIRE_EMPLOYED
            keep[i] &= emp[i] == 1
        end
        if keep[i] && FULL_TIME_FULL_YEAR
            keep[i] &= hrs[i] >= MIN_USUAL_HOURS && weeks[i] >= MIN_WKSWORK2_CODE
        end
    end

    cols = [Symbol(c) for c in ["YEAR", "PERWT", "GROUP", RAW_WAGE_VAR, "AGE", "UHRSWORK", "EDUC", "STATEFIP", "METRO", "OCC", "IND"] if has_column(df, c)]
    d = df[keep, cols]
    d.YEAR = Int.(round.(to_float.(d.YEAR)))
    d.WEIGHT = to_float.(d.PERWT)
    d.WAGE_RAW = to_float.(d[!, Symbol(RAW_WAGE_VAR)])
    d.GROUP = String.(d.GROUP)
    d.AGE = to_float.(d.AGE)
    d.AGE2 = d.AGE .^ 2
    if has_column(d, :UHRSWORK); d.UHRSWORK = to_float.(d.UHRSWORK); end
    if has_column(d, :EDUC); d.EDUC = to_float.(d.EDUC); end
    if has_column(d, :STATEFIP); d.STATEFIP = to_float.(d.STATEFIP); end
    if has_column(d, :METRO); d.METRO = to_float.(d.METRO); end
    if has_column(d, :OCC)
        d.OCC = to_float.(d.OCC)
        d.OCC_COARSE = floor.(d.OCC ./ OCC_DIVISOR)
    end
    if has_column(d, :IND)
        d.IND = to_float.(d.IND)
        d.IND_COARSE = floor.(d.IND ./ IND_DIVISOR)
    end
    return d
end

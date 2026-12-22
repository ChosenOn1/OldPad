# Catch the common synchronous AppKit entry points, including chained calls
# split across lines. See Docs/Development.md for the broader interaction review.
{
    sub(/\/\/.*/, "")
    if ($0 ~ /(^|[^[:alnum:]_])(runModal|runModalSession|beginModalSession|NSRun(Informational|Critical)?AlertPanel)([^[:alnum:]_]|$)/) {
        printf "%s:%d: blocking dialog in OldPad. Use Surface.confirm or reportFailure (Docs/Development.md).\n", FILENAME, FNR
        blocked = 1
    }
}
END { if (blocked) exit 1 }

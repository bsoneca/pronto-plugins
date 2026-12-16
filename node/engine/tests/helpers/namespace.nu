def ns-lease-path [w: record]: nothing -> string { $w.state | path join lease pronto-release }

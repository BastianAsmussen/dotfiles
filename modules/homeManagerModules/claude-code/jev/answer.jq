.answers[0] | select(.confidence >= $min) | "\(.choice) \(.confidence)"

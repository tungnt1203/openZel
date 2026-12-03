/// Chuẩn hoá về E.164. Số bắt đầu bằng 0 được hiểu là số Việt Nam.
pub fn normalize(input: &str) -> Option<String> {
    let s: String = input.chars().filter(|c| !matches!(c, ' ' | '.' | '-')).collect();
    let digits = s.strip_prefix('+').unwrap_or(&s);
    if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let full = if s.starts_with('+') {
        digits.to_string()
    } else {
        format!("84{}", digits.strip_prefix('0')?)
    };
    let valid = match full.strip_prefix("84") {
        Some(national) => national.len() == 9 && !national.starts_with('0'),
        None => (8..=15).contains(&full.len()) && !full.starts_with('0'),
    };
    valid.then(|| format!("+{full}"))
}

#[cfg(test)]
mod tests {
    use super::normalize;

    #[test]
    fn same_number_in_different_forms() {
        for input in ["0912345678", "+84912345678", "091 234 5678", "091-234.5678"] {
            assert_eq!(normalize(input).as_deref(), Some("+84912345678"), "{input}");
        }
        assert_eq!(normalize("+14155552671").as_deref(), Some("+14155552671"));
    }

    #[test]
    fn rejects_invalid() {
        for input in ["", "+", "912345678", "09123", "+840912345678", "09a2345678", "++84912345678"] {
            assert_eq!(normalize(input), None, "{input}");
        }
    }
}

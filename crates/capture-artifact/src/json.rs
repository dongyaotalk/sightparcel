use crate::Error;
use sightparcel_core::{Budget, Error as CoreError};
use std::collections::BTreeMap;

pub const MAX_MANIFEST_BYTES: usize = 2 * 1024 * 1024;
pub const MAX_JSON_DEPTH: usize = 32;

#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) enum JsonValue {
    Null,
    Bool(bool),
    Int(i64),
    Uint(u64),
    Str(String),
    Array(Vec<JsonValue>),
    Object(BTreeMap<String, JsonValue>),
}

impl JsonValue {
    pub(crate) fn as_object(&self) -> Option<&BTreeMap<String, JsonValue>> {
        match self {
            Self::Object(map) => Some(map),
            _ => None,
        }
    }

    pub(crate) fn as_array(&self) -> Option<&[JsonValue]> {
        match self {
            Self::Array(items) => Some(items),
            _ => None,
        }
    }

    pub(crate) fn as_str(&self) -> Option<&str> {
        match self {
            Self::Str(s) => Some(s),
            _ => None,
        }
    }

    pub(crate) fn as_bool(&self) -> Option<bool> {
        match self {
            Self::Bool(b) => Some(*b),
            _ => None,
        }
    }

    pub(crate) fn as_i64(&self) -> Option<i64> {
        match *self {
            Self::Int(v) => Some(v),
            Self::Uint(v) => i64::try_from(v).ok(),
            _ => None,
        }
    }

    pub(crate) fn as_u64(&self) -> Option<u64> {
        match *self {
            Self::Uint(v) => Some(v),
            Self::Int(v) => u64::try_from(v).ok(),
            _ => None,
        }
    }

    pub(crate) fn as_u32(&self) -> Option<u32> {
        self.as_u64().and_then(|v| u32::try_from(v).ok())
    }

    pub(crate) fn as_u8(&self) -> Option<u8> {
        self.as_u64().and_then(|v| u8::try_from(v).ok())
    }
}

pub(crate) fn parse_strict(bytes: &[u8], budget: &Budget) -> Result<JsonValue, Error> {
    if bytes.is_empty() {
        return Err(Error::InvalidManifest("empty manifest"));
    }
    if bytes.len() > MAX_MANIFEST_BYTES {
        return Err(Error::InvalidManifest("manifest exceeds 2 MiB limit"));
    }
    if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return Err(Error::InvalidManifest("UTF-8 BOM is not allowed"));
    }
    let text = std::str::from_utf8(bytes)
        .map_err(|_| Error::InvalidManifest("manifest must be valid UTF-8"))?;
    let ast_reserve = bytes.len().checked_mul(4).ok_or(CoreError::Overflow)?;
    let _work = budget.reserve(ast_reserve)?;
    let mut parser = Parser { text, pos: 0 };
    parser.skip_ws();
    let value = parser.parse_value(0)?;
    parser.skip_ws();
    if parser.pos != parser.text.len() {
        return Err(Error::InvalidManifest("trailing content after JSON value"));
    }
    Ok(value)
}

pub(crate) fn to_canonical_bytes(value: &JsonValue) -> Result<Vec<u8>, Error> {
    let mut out = Vec::new();
    write_value(value, &mut out, 0)?;
    out.push(b'\n');
    if out.len() > MAX_MANIFEST_BYTES {
        return Err(Error::InvalidManifest("serialized manifest exceeds 2 MiB"));
    }
    Ok(out)
}

fn write_value(value: &JsonValue, out: &mut Vec<u8>, depth: usize) -> Result<(), Error> {
    match value {
        JsonValue::Null => out.extend_from_slice(b"null"),
        JsonValue::Bool(true) => out.extend_from_slice(b"true"),
        JsonValue::Bool(false) => out.extend_from_slice(b"false"),
        JsonValue::Int(v) => out.extend_from_slice(v.to_string().as_bytes()),
        JsonValue::Uint(v) => out.extend_from_slice(v.to_string().as_bytes()),
        JsonValue::Str(s) => write_string(s, out),
        JsonValue::Array(items) => {
            let next = depth + 1;
            if next > MAX_JSON_DEPTH {
                return Err(Error::InvalidManifest("manifest nesting exceeds depth 32"));
            }
            out.push(b'[');
            for (idx, item) in items.iter().enumerate() {
                if idx > 0 {
                    out.push(b',');
                }
                write_value(item, out, next)?;
            }
            out.push(b']');
        }
        JsonValue::Object(map) => {
            let next = depth + 1;
            if next > MAX_JSON_DEPTH {
                return Err(Error::InvalidManifest("manifest nesting exceeds depth 32"));
            }
            out.push(b'{');
            for (idx, (k, v)) in map.iter().enumerate() {
                if idx > 0 {
                    out.push(b',');
                }
                write_string(k, out);
                out.push(b':');
                write_value(v, out, next)?;
            }
            out.push(b'}');
        }
    }
    Ok(())
}

fn write_string(s: &str, out: &mut Vec<u8>) {
    out.push(b'"');
    for ch in s.chars() {
        match ch {
            '"' => out.extend_from_slice(b"\\\""),
            '\\' => out.extend_from_slice(b"\\\\"),
            '\x08' => out.extend_from_slice(b"\\b"),
            '\x0c' => out.extend_from_slice(b"\\f"),
            '\n' => out.extend_from_slice(b"\\n"),
            '\r' => out.extend_from_slice(b"\\r"),
            '\t' => out.extend_from_slice(b"\\t"),
            c if (c as u32) < 0x20 => {
                let code = c as u32;
                out.extend_from_slice(format!("\\u{code:04x}").as_bytes());
            }
            c => {
                let mut buf = [0u8; 4];
                out.extend_from_slice(c.encode_utf8(&mut buf).as_bytes());
            }
        }
    }
    out.push(b'"');
}

struct Parser<'a> {
    text: &'a str,
    pos: usize,
}

impl<'a> Parser<'a> {
    fn peek(&self) -> Option<u8> {
        self.text.as_bytes().get(self.pos).copied()
    }

    fn skip_ws(&mut self) {
        while let Some(b) = self.peek() {
            if matches!(b, b' ' | b'\t' | b'\r' | b'\n') {
                self.pos += 1;
            } else {
                break;
            }
        }
    }

    fn expect(&mut self, expected: &[u8]) -> Result<(), Error> {
        if self.text.as_bytes()[self.pos..].starts_with(expected) {
            self.pos += expected.len();
            Ok(())
        } else {
            Err(Error::InvalidManifest("malformed JSON token"))
        }
    }

    fn parse_value(&mut self, depth: usize) -> Result<JsonValue, Error> {
        match self.peek() {
            Some(b'{') => self.parse_object(depth + 1),
            Some(b'[') => self.parse_array(depth + 1),
            Some(b'"') => self.parse_string().map(JsonValue::Str),
            Some(b't') => {
                self.expect(b"true")?;
                Ok(JsonValue::Bool(true))
            }
            Some(b'f') => {
                self.expect(b"false")?;
                Ok(JsonValue::Bool(false))
            }
            Some(b'n') => {
                self.expect(b"null")?;
                Ok(JsonValue::Null)
            }
            Some(b'-' | b'0'..=b'9') => self.parse_integer(),
            _ => Err(Error::InvalidManifest("unexpected JSON token")),
        }
    }

    fn parse_object(&mut self, depth: usize) -> Result<JsonValue, Error> {
        if depth > MAX_JSON_DEPTH {
            return Err(Error::InvalidManifest("manifest nesting exceeds depth 32"));
        }
        self.pos += 1; // '{'
        self.skip_ws();
        let mut map = BTreeMap::new();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Ok(JsonValue::Object(map));
        }
        loop {
            self.skip_ws();
            if self.peek() != Some(b'"') {
                return Err(Error::InvalidManifest("expected object key string"));
            }
            let key = self.parse_string()?;
            if map.contains_key(&key) {
                return Err(Error::InvalidManifest("duplicate JSON key"));
            }
            self.skip_ws();
            self.expect(b":")?;
            self.skip_ws();
            let val = self.parse_value(depth)?;
            map.insert(key, val);
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b'}') => {
                    self.pos += 1;
                    return Ok(JsonValue::Object(map));
                }
                _ => return Err(Error::InvalidManifest("expected ',' or '}' in object")),
            }
        }
    }

    fn parse_array(&mut self, depth: usize) -> Result<JsonValue, Error> {
        if depth > MAX_JSON_DEPTH {
            return Err(Error::InvalidManifest("manifest nesting exceeds depth 32"));
        }
        self.pos += 1; // '['
        self.skip_ws();
        let mut items = Vec::new();
        if self.peek() == Some(b']') {
            self.pos += 1;
            return Ok(JsonValue::Array(items));
        }
        loop {
            self.skip_ws();
            items.push(self.parse_value(depth)?);
            self.skip_ws();
            match self.peek() {
                Some(b',') => self.pos += 1,
                Some(b']') => {
                    self.pos += 1;
                    return Ok(JsonValue::Array(items));
                }
                _ => return Err(Error::InvalidManifest("expected ',' or ']' in array")),
            }
        }
    }

    fn parse_string(&mut self) -> Result<String, Error> {
        self.pos += 1; // '"'
        let mut out = String::new();
        while self.pos < self.text.len() {
            let b = self.text.as_bytes()[self.pos];
            match b {
                b'"' => {
                    self.pos += 1;
                    return Ok(out);
                }
                b'\\' => {
                    self.pos += 1;
                    let esc = self
                        .peek()
                        .ok_or(Error::InvalidManifest("unterminated escape"))?;
                    self.pos += 1;
                    match esc {
                        b'"' => out.push('"'),
                        b'\\' => out.push('\\'),
                        b'/' => out.push('/'),
                        b'b' => out.push('\x08'),
                        b'f' => out.push('\x0c'),
                        b'n' => out.push('\n'),
                        b'r' => out.push('\r'),
                        b't' => out.push('\t'),
                        b'u' => {
                            let code = self.parse_hex4()?;
                            if (0xD800..=0xDBFF).contains(&code) {
                                self.expect(b"\\u")?;
                                let low = self.parse_hex4()?;
                                if !(0xDC00..=0xDFFF).contains(&low) {
                                    return Err(Error::InvalidManifest("invalid surrogate pair"));
                                }
                                let scalar = 0x10000
                                    + (((u32::from(code) - 0xD800) << 10)
                                        | (u32::from(low) - 0xDC00));
                                let ch = char::from_u32(scalar)
                                    .ok_or(Error::InvalidManifest("invalid unicode scalar"))?;
                                out.push(ch);
                            } else if (0xDC00..=0xDFFF).contains(&code) {
                                return Err(Error::InvalidManifest("unexpected low surrogate"));
                            } else {
                                let ch = char::from_u32(u32::from(code))
                                    .ok_or(Error::InvalidManifest("invalid unicode scalar"))?;
                                out.push(ch);
                            }
                        }
                        _ => return Err(Error::InvalidManifest("invalid string escape")),
                    }
                }
                0x00..=0x1F => {
                    return Err(Error::InvalidManifest("unescaped control character"));
                }
                _ => {
                    let rest = self
                        .text
                        .get(self.pos..)
                        .ok_or(Error::InvalidManifest("invalid UTF-8"))?;
                    let ch = rest
                        .chars()
                        .next()
                        .ok_or(Error::InvalidManifest("unterminated string"))?;
                    out.push(ch);
                    self.pos += ch.len_utf8();
                }
            }
        }
        Err(Error::InvalidManifest("unterminated JSON string"))
    }

    fn parse_hex4(&mut self) -> Result<u16, Error> {
        if self.pos + 4 > self.text.len() {
            return Err(Error::InvalidManifest("truncated unicode escape"));
        }
        let slice = self
            .text
            .get(self.pos..self.pos + 4)
            .ok_or(Error::InvalidManifest("invalid unicode escape"))?;
        let val = u16::from_str_radix(slice, 16)
            .map_err(|_| Error::InvalidManifest("invalid hex in unicode escape"))?;
        self.pos += 4;
        Ok(val)
    }

    fn parse_integer(&mut self) -> Result<JsonValue, Error> {
        let start = self.pos;
        let negative = if self.peek() == Some(b'-') {
            self.pos += 1;
            true
        } else {
            false
        };
        match self.peek() {
            Some(b'0') => {
                self.pos += 1;
                if matches!(self.peek(), Some(b'0'..=b'9')) {
                    return Err(Error::InvalidManifest("leading zero in JSON number"));
                }
            }
            Some(b'1'..=b'9') => {
                self.pos += 1;
                while matches!(self.peek(), Some(b'0'..=b'9')) {
                    self.pos += 1;
                }
            }
            _ => return Err(Error::InvalidManifest("malformed JSON number")),
        }
        if matches!(self.peek(), Some(b'.' | b'e' | b'E')) {
            return Err(Error::InvalidManifest(
                "floating-point numbers are not allowed in manifest",
            ));
        }
        let slice = self
            .text
            .get(start..self.pos)
            .ok_or(Error::InvalidManifest("invalid number bytes"))?;
        if negative {
            if slice == "-0" {
                return Err(Error::InvalidManifest("negative zero is not allowed"));
            }
            let v = slice
                .parse::<i64>()
                .map_err(|_| Error::InvalidManifest("integer out of i64 range"))?;
            Ok(JsonValue::Int(v))
        } else {
            let v = slice
                .parse::<u64>()
                .map_err(|_| Error::InvalidManifest("integer out of u64 range"))?;
            Ok(JsonValue::Uint(v))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_duplicate_keys_trailing_content_and_depth_33() {
        let budget = Budget::default();
        assert!(matches!(
            parse_strict(br#"{"a":1,"a":2}"#, &budget),
            Err(Error::InvalidManifest("duplicate JSON key"))
        ));
        assert!(matches!(
            parse_strict(br#"{"a":1} trailing"#, &budget),
            Err(Error::InvalidManifest("trailing content after JSON value"))
        ));
        let depth_32 = format!("{}0{}", "[".repeat(32), "]".repeat(32));
        assert!(parse_strict(depth_32.as_bytes(), &budget).is_ok());
        let depth_33 = format!("{}0{}", "[".repeat(33), "]".repeat(33));
        assert!(matches!(
            parse_strict(depth_33.as_bytes(), &budget),
            Err(Error::InvalidManifest("manifest nesting exceeds depth 32"))
        ));
    }
}

#[cfg(test)]
#[test]
fn utf8_boundaries_and_escaped_keys_stay_strict() {
    let b = Budget::default();
    let valid = r#""a視笺\ud83d\ude80b""#;
    assert_eq!(
        parse_strict(valid.as_bytes(), &b).unwrap().as_str(),
        Some("a視笺🚀b")
    );
    for invalid in [r#""\u123视""#, r#"{"视":1,"\u89c6":2}"#, r#""\ud800x""#] {
        assert!(parse_strict(invalid.as_bytes(), &b).is_err());
    }
    assert!(parse_strict(b"\"\xff\"", &b).is_err());
}

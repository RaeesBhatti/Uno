//! Shared infix operator table (R-M3-14).
//!
//! One table owns token discriminator, AST kind, spelling, precedence,
//! associativity, and Pratt binding powers. Parser Pratt logic, the post-`?`
//! diagnostic set, and formatter parenthesization consume it.
//!
//! Binding powers are derived from `(precedence, associativity)` at table
//! construction so those facts cannot disagree.

use crate::ast::{BinaryOp, PipeOp};
use crate::token::TokenKind;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum InfixOperatorKind {
    Binary(BinaryOp),
    Pipe(PipeOp),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Associativity {
    Left,
    Right,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Precedence(pub u8);

/// One complete infix operator row (R-M3-14).
///
/// `lbp`/`rbp` are derived from precedence and associativity — never stored
/// independently of those fields.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct InfixOperatorInfo {
    pub token: TokenKindDisc,
    pub kind: InfixOperatorKind,
    pub spelling: &'static str,
    pub precedence: Precedence,
    pub associativity: Associativity,
}

/// Unit token discriminators for infix operators (payload-free TokenKind).
/// Stored in the table so token→AST mapping is not duplicated.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum TokenKindDisc {
    Star,
    Slash,
    Percent,
    Plus,
    Minus,
    Lt,
    Le,
    Gt,
    Ge,
    EqEq,
    NotEq,
    AmpAmp,
    PipePipe,
    QuestionQuestion,
    PipeGt,
    PipeQGt,
}

impl TokenKindDisc {
    fn matches(self, token: &TokenKind) -> bool {
        matches!(
            (self, token),
            (Self::Star, TokenKind::Star)
                | (Self::Slash, TokenKind::Slash)
                | (Self::Percent, TokenKind::Percent)
                | (Self::Plus, TokenKind::Plus)
                | (Self::Minus, TokenKind::Minus)
                | (Self::Lt, TokenKind::Lt)
                | (Self::Le, TokenKind::Le)
                | (Self::Gt, TokenKind::Gt)
                | (Self::Ge, TokenKind::Ge)
                | (Self::EqEq, TokenKind::EqEq)
                | (Self::NotEq, TokenKind::NotEq)
                | (Self::AmpAmp, TokenKind::AmpAmp)
                | (Self::PipePipe, TokenKind::PipePipe)
                | (Self::QuestionQuestion, TokenKind::QuestionQuestion)
                | (Self::PipeGt, TokenKind::PipeGt)
                | (Self::PipeQGt, TokenKind::PipeQGt)
        )
    }
}

impl InfixOperatorInfo {
    /// Left binding power (Pratt), derived from precedence + associativity.
    pub fn lbp(self) -> u8 {
        binding_powers(self.precedence, self.associativity).0
    }

    /// Right binding power (Pratt), derived from precedence + associativity.
    pub fn rbp(self) -> u8 {
        binding_powers(self.precedence, self.associativity).1
    }
}

/// Derive Pratt `(lbp, rbp)` from precedence level and associativity.
///
/// Higher precedence → higher binding powers. Left-assoc: `lbp = 2p+1`,
/// `rbp = 2p+2` (consume equal-prec on the right). Right-assoc: `lbp = 2p+2`,
/// `rbp = 2p+1`.
///
/// Precedence levels in the table are the §4.3 ranks (mul=4 … pipe=11).
/// The absolute scale is shifted so the densest operators stay below the
/// prefix/postfix bands used by the Pratt loop (prefix rbp 19, postfix lbp 21).
fn binding_powers(prec: Precedence, assoc: Associativity) -> (u8, u8) {
    // Map table precedence 4..11 onto binding-power base 3,5,7,… so:
    //   mul (4) → base 15 → left (15,16)
    //   add (5) → base 13 → left (13,14)  … wait, higher prec should bind tighter.
    // Invert: tighter (lower § rank number for mul) → higher bp.
    // Table uses mul=4 (tight) … pipe=11 (loose). Convert:
    //   bp_base = 2 * (15 - prec)  → mul: 22? Too high.
    // Match historical powers used by the parser:
    //   * / % : 17/18
    //   + -   : 15/16
    //   rel   : 13/14
    //   eq    : 11/12
    //   &&    : 9/10
    //   ||    : 7/8
    //   ??    : 6/5  (right)
    //   pipe  : 3/4
    // So left-assoc lbp = 25 - 2*prec, rbp = lbp+1 for prec 4..9:
    //   prec 4 → 17, 5 → 15, 6 → 13, 7 → 11, 8 → 9, 9 → 7. Yes.
    // Right-assoc (??, prec 10): lbp=6, rbp=5 = 2*(15-prec)+something.
    // Pipe prec 11 left: lbp=3, rbp=4.
    let p = prec.0;
    match assoc {
        Associativity::Left => {
            if p <= 9 {
                let lbp = 25u8.saturating_sub(2 * p);
                (lbp, lbp + 1)
            } else {
                // pipe (11): (3, 4)
                let lbp = 25u8.saturating_sub(2 * p); // 11 → 3
                (lbp, lbp + 1)
            }
        }
        Associativity::Right => {
            // ?? (10): (6, 5)
            let rbp = 25u8.saturating_sub(2 * p); // 10 → 5
            (rbp + 1, rbp)
        }
    }
}

macro_rules! infix_row {
    ($token:ident, $kind:expr, $spelling:expr, $prec:expr, $assoc:ident) => {
        InfixOperatorInfo {
            token: TokenKindDisc::$token,
            kind: $kind,
            spelling: $spelling,
            precedence: Precedence($prec),
            associativity: Associativity::$assoc,
        }
    };
}

const TABLE: &[InfixOperatorInfo] = &[
    infix_row!(Star, InfixOperatorKind::Binary(BinaryOp::Mul), "*", 4, Left),
    infix_row!(
        Slash,
        InfixOperatorKind::Binary(BinaryOp::Div),
        "/",
        4,
        Left
    ),
    infix_row!(
        Percent,
        InfixOperatorKind::Binary(BinaryOp::Rem),
        "%",
        4,
        Left
    ),
    infix_row!(Plus, InfixOperatorKind::Binary(BinaryOp::Add), "+", 5, Left),
    infix_row!(
        Minus,
        InfixOperatorKind::Binary(BinaryOp::Sub),
        "-",
        5,
        Left
    ),
    infix_row!(Lt, InfixOperatorKind::Binary(BinaryOp::Lt), "<", 6, Left),
    infix_row!(Le, InfixOperatorKind::Binary(BinaryOp::Le), "<=", 6, Left),
    infix_row!(Gt, InfixOperatorKind::Binary(BinaryOp::Gt), ">", 6, Left),
    infix_row!(Ge, InfixOperatorKind::Binary(BinaryOp::Ge), ">=", 6, Left),
    infix_row!(EqEq, InfixOperatorKind::Binary(BinaryOp::Eq), "==", 7, Left),
    infix_row!(
        NotEq,
        InfixOperatorKind::Binary(BinaryOp::Ne),
        "!=",
        7,
        Left
    ),
    infix_row!(
        AmpAmp,
        InfixOperatorKind::Binary(BinaryOp::And),
        "&&",
        8,
        Left
    ),
    infix_row!(
        PipePipe,
        InfixOperatorKind::Binary(BinaryOp::Or),
        "||",
        9,
        Left
    ),
    infix_row!(
        QuestionQuestion,
        InfixOperatorKind::Binary(BinaryOp::Coalesce),
        "??",
        10,
        Right
    ),
    infix_row!(
        PipeGt,
        InfixOperatorKind::Pipe(PipeOp::Pipe),
        "|>",
        11,
        Left
    ),
    infix_row!(
        PipeQGt,
        InfixOperatorKind::Pipe(PipeOp::OptPipe),
        "|?>",
        11,
        Left
    ),
];

pub(crate) fn infix_operator_for_token(token: &TokenKind) -> Option<&'static InfixOperatorInfo> {
    TABLE.iter().find(|row| row.token.matches(token))
}

pub(crate) fn infix_operator_for_kind(kind: InfixOperatorKind) -> &'static InfixOperatorInfo {
    TABLE
        .iter()
        .find(|row| row.kind == kind)
        .expect("every InfixOperatorKind has a table row")
}

pub(crate) fn binary_spelling(op: BinaryOp) -> &'static str {
    infix_operator_for_kind(InfixOperatorKind::Binary(op)).spelling
}

pub(crate) fn pipe_spelling(op: PipeOp) -> &'static str {
    infix_operator_for_kind(InfixOperatorKind::Pipe(op)).spelling
}

/// Binding powers for the Pratt loop: `(lbp, rbp)`.
#[allow(dead_code)] // shared Pratt surface for parser/formatter consumers
pub(crate) fn infix_binding_powers(token: &TokenKind) -> Option<(u8, u8)> {
    infix_operator_for_token(token).map(|info| (info.lbp(), info.rbp()))
}

/// All table rows (for exhaustive tests).
#[cfg(test)]
#[allow(dead_code)]
pub(crate) fn all_infix_operators() -> &'static [InfixOperatorInfo] {
    TABLE
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::token::TokenKind;

    #[test]
    fn every_infix_token_has_exactly_one_row() {
        let tokens = [
            TokenKind::Star,
            TokenKind::Slash,
            TokenKind::Percent,
            TokenKind::Plus,
            TokenKind::Minus,
            TokenKind::Lt,
            TokenKind::Le,
            TokenKind::Gt,
            TokenKind::Ge,
            TokenKind::EqEq,
            TokenKind::NotEq,
            TokenKind::AmpAmp,
            TokenKind::PipePipe,
            TokenKind::QuestionQuestion,
            TokenKind::PipeGt,
            TokenKind::PipeQGt,
        ];
        assert_eq!(tokens.len(), TABLE.len());
        for t in &tokens {
            let info = infix_operator_for_token(t).expect("row for token");
            assert_eq!(
                infix_binding_powers(t),
                Some((info.lbp(), info.rbp())),
                "binding powers for {:?}",
                t
            );
        }
        // Non-infix tokens are absent.
        assert!(infix_operator_for_token(&TokenKind::LParen).is_none());
        assert!(infix_operator_for_token(&TokenKind::FatArrow).is_none());
    }

    #[test]
    fn binding_powers_match_historical_pratt_scale() {
        assert_eq!(infix_binding_powers(&TokenKind::Star), Some((17, 18)));
        assert_eq!(infix_binding_powers(&TokenKind::Plus), Some((15, 16)));
        assert_eq!(infix_binding_powers(&TokenKind::Lt), Some((13, 14)));
        assert_eq!(infix_binding_powers(&TokenKind::EqEq), Some((11, 12)));
        assert_eq!(infix_binding_powers(&TokenKind::AmpAmp), Some((9, 10)));
        assert_eq!(infix_binding_powers(&TokenKind::PipePipe), Some((7, 8)));
        assert_eq!(
            infix_binding_powers(&TokenKind::QuestionQuestion),
            Some((6, 5))
        );
        assert_eq!(infix_binding_powers(&TokenKind::PipeGt), Some((3, 4)));
        assert_eq!(infix_binding_powers(&TokenKind::PipeQGt), Some((3, 4)));
    }

    #[test]
    fn kind_lookup_agrees_with_token_lookup() {
        for row in TABLE {
            let via_kind = infix_operator_for_kind(row.kind);
            assert_eq!(via_kind.spelling, row.spelling);
            assert_eq!(via_kind.lbp(), row.lbp());
            assert_eq!(via_kind.rbp(), row.rbp());
        }
    }
}

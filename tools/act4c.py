#!/usr/bin/env python3
"""
act4c.py - Self-contained compiler for the ACT4 systems programming language
targeting the MicroRISC4 16-bit word-addressed processor architecture.
"""

import sys
import os
import re
import math
import struct
import argparse
from typing import List, Dict, Optional, Any, Union, Tuple

def float_to_fp16_bits(val: float) -> int:
    """Encode a Python float into exact IEEE-754-2008 binary16 (uint16, RNE)."""
    if math.isnan(val):
        return 0x7E00
    try:
        return struct.unpack("<H", struct.pack("<e", val))[0]
    except OverflowError:
        return 0xFC00 if math.copysign(1.0, val) < 0 else 0x7C00

def float_to_fp4_bits(val: float) -> int:
    """Encode a Python float into exact OCP MXFP4 (E2M1) 4-bit nibble (RNE, saturating)."""
    if math.isnan(val):
        return 0x0
    neg = math.copysign(1.0, val) < 0.0
    ax = abs(val)
    if ax <= 0.25:
        code = 0
    elif ax < 0.75:
        code = 1
    elif ax <= 1.25:
        code = 2
    elif ax < 1.75:
        code = 3
    elif ax <= 2.5:
        code = 4
    elif ax < 3.5:
        code = 5
    elif ax <= 5.0:
        code = 6
    else:
        code = 7
    return (0x8 if neg else 0x0) | code

def f16_bits_to_fp4_bits(f16: int) -> int:
    """Exact mirror of hardware Fp4x4Accelerator F16_TO_FP4 (RNE, saturating)."""
    sgn = (f16 >> 15) & 1
    abs15 = f16 & 0x7FFF
    if abs15 > 0x7C00:
        return 0x0
    if abs15 <= 0x3400:
        mag = 0
    elif abs15 < 0x3A00:
        mag = 1
    elif abs15 <= 0x3D00:
        mag = 2
    elif abs15 < 0x3F00:
        mag = 3
    elif abs15 <= 0x4100:
        mag = 4
    elif abs15 < 0x4300:
        mag = 5
    elif abs15 <= 0x4500:
        mag = 6
    else:
        mag = 7
    return (sgn << 3) | mag

# ==============================================================================
# Lexer Token Specification
# ==============================================================================

TOKEN_TYPES = [
    ("COMMENT",    r"//[^\n\r]*"),
    ("WHITESPACE", r"[ \t\n\r]+"),
    ("HEX_LIT",    r"0[xX][0-9a-fA-F]+"),
    ("BIN_LIT",    r"0[bB][01]+"),
    ("FLOAT_LIT",  r"[0-9]+\.[0-9]+(?:[eE][+-]?[0-9]+)?|[0-9]+[eE][+-]?[0-9]+"),
    ("DEC_LIT",    r"[0-9]+"),
    ("STR_LIT",    r'"([^"\\]|\\.)*"'),
    ("CHAR_LIT",   r"'([^'\\]|\\.)*'"),
    ("ARROW",      r"->"),
    ("LE",         r"<="),
    ("GE",         r">="),
    ("EQ",         r"=="),
    ("NE",         r"!="),
    ("SHL_ASSIGN", r"<<="),
    ("SHR_ASSIGN", r">>="),
    ("SHL",        r"<<"),
    ("SHR",        r">>"),
    ("LOG_AND",    r"&&"),
    ("LOG_OR",     r"\|\|"),
    ("INC",        r"\+\+"),
    ("DEC",        r"--"),
    ("ADD_ASSIGN", r"\+="),
    ("SUB_ASSIGN", r"-="),
    ("MUL_ASSIGN", r"\*="),
    ("DIV_ASSIGN", r"/="),
    ("MOD_ASSIGN", r"%="),
    ("AND_ASSIGN", r"&="),
    ("OR_ASSIGN",  r"\|="),
    ("XOR_ASSIGN", r"\^="),
    ("ASSIGN",     r"="),
    ("LT",         r"<"),
    ("GT",         r">"),
    ("PLUS",       r"\+"),
    ("MINUS",      r"-"),
    ("STAR",       r"\*"),
    ("SLASH",      r"/"),
    ("PERCENT",    r"%"),
    ("AMP",        r"&"),
    ("PIPE",       r"\|"),
    ("CARET",      r"\^"),
    ("TILDE",      r"~"),
    ("BANG",       r"!"),
    ("AT",         r"@"),
    ("DOT",        r"\."),
    ("LPAREN",     r"\("),
    ("RPAREN",     r"\)"),
    ("LBRACE",     r"\{"),
    ("RBRACE",     r"\}"),
    ("LBRACKET",   r"\["),
    ("RBRACKET",   r"\]"),
    ("COMMA",      r","),
    ("COLON",      r":"),
    ("SEMI",       r";"),
    ("IDENT",      r"[A-Za-z_][A-Za-z0-9_]*"),
]

KEYWORDS = {
    "u16", "f16", "fp4", "fp4x4", "fp8", "fp8x2", "bf16", "void", "type", "enum", "func", "const", "if", "else", "while",
    "for", "switch", "return", "break", "continue", "asm", "trap", "sizeof", "import",
    "getbyte", "setbyte", "true", "false",
    "chan", "mbox", "send", "recv", "select", "case", "default", "spawn"
}

# Built-in OCP FP8 (E4M3FN / E5M2) fp8 / fp8x2 intrinsics: name -> (cmd, arity, return_type)
FP8_INTRINSICS: Dict[str, Tuple[int, int, str]] = {
    "fp8x2_add":       (0x0, 2, "fp8x2"),
    "fp8x2_sub":       (0x1, 2, "fp8x2"),
    "fp8x2_mul":       (0x2, 2, "fp8x2"),
    "fp8x2_min":       (0x3, 2, "fp8x2"),
    "fp8x2_max":       (0x4, 2, "fp8x2"),
    "fp8x2_abs":       (0x5, 1, "fp8x2"),
    "fp8x2_neg":       (0x6, 1, "fp8x2"),
    "fp8x2_dot":       (0x7, 2, "f16"),
    "f16_to_fp8":      (0x9, 1, "fp8"),
    "fp8_to_f16":      (0xA, 2, "f16"),
    "fp8x2_extract":   (0xC, 2, "fp8"),
    "fp8x2_bits":      (-1,  1, "u16"),
    "fp8x2_from_bits": (-1,  1, "fp8x2"),
    "fp8_bits":        (-1,  1, "u16"),
    "fp8_from_bits":   (-1,  1, "fp8"),
}

# Built-in Brain Float16 (BF16, IEEE RNE) intrinsics: name -> (cmd, arity, return_type)
BF16_INTRINSICS: Dict[str, Tuple[int, int, str]] = {
    "bf16_add":         (0x0, 2, "bf16"),
    "bf16_sub":         (0x1, 2, "bf16"),
    "bf16_mul":         (0x2, 2, "bf16"),
    "bf16_div":         (0x3, 2, "bf16"),
    "bf16_sqrt":        (0x4, 1, "bf16"),
    "bf16_itof":        (0x5, 1, "bf16"),
    "bf16_utof":        (0x6, 1, "bf16"),
    "bf16_ftoi":        (0x7, 1, "u16"),
    "bf16_ftou":        (0x8, 1, "u16"),
    "bf16_cmp":         (0x9, 2, "u16"),
    "bf16_abs":         (0xA, 1, "bf16"),
    "bf16_neg":         (0xB, 1, "bf16"),
    "bf16_min":         (0xC, 2, "bf16"),
    "bf16_max":         (0xD, 2, "bf16"),
    "f16_to_bf16":      (0xE, 1, "bf16"),
    "bf16_to_f16":      (0xF, 1, "f16"),
    "bf16_flags":       (-2,  0, "u16"),
    "bf16_clear_flags": (-3,  0, "void"),
    "bf16_bits":        (-1,  1, "u16"),
    "bf16_from_bits":   (-1,  1, "bf16"),
}

# Built-in FP16 intrinsics: name -> (fpu_op, arity, return_type)
FPU_INTRINSICS: Dict[str, Tuple[str, int, str]] = {
    "f16_sqrt":        ("SQRT",        1, "f16"),
    "f16_abs":         ("ABS",         1, "f16"),
    "f16_min":         ("MIN",         2, "f16"),
    "f16_max":         ("MAX",         2, "f16"),
    "itof":            ("ITOF",        1, "f16"),
    "utof":            ("UTOF",        1, "f16"),
    "ftoi":            ("FTOI",        1, "u16"),
    "ftou":            ("FTOU",        1, "u16"),
    "f16_bits":        ("BITS",        1, "u16"),
    "f16_from_bits":   ("FROM_BITS",   1, "f16"),
    "f16_flags":       ("FLAGS",       0, "u16"),
    "f16_clear_flags": ("CLEAR_FLAGS", 0, "u16"),
}

# Hardware FPU16 opcode numbers (MMIO 0x0032 FPU_CMD_STAT[3:0])
FPU_HW_OPCODES: Dict[str, int] = {
    "ADD":  0x0,
    "SUB":  0x1,
    "MUL":  0x2,
    "DIV":  0x3,
    "SQRT": 0x4,
    "ITOF": 0x5,
    "UTOF": 0x6,
    "FTOI": 0x7,
    "FTOU": 0x8,
    "CMP":  0x9,
    "ABS":  0xA,
    "NEG":  0xB,
    "MIN":  0xC,
    "MAX":  0xD,
}

# Built-in OCP MXFP4 (E2M1) fp4 / fp4x4 intrinsics: name -> (op, arity, return_type)
# arity == -1 means 1 or 2 arguments (e.g., fp4_to_f16(s) or fp4_to_f16(v, lane))
FP4_INTRINSICS: Dict[str, Tuple[str, int, str]] = {
    "fp4x4_dot":       ("DOT",        2, "f16"),
    "fp4x4_dot_acc":   ("DOT_ACC",    3, "f16"),
    "fp4x4_min":       ("MIN",        2, "fp4x4"),
    "fp4x4_max":       ("MAX",        2, "fp4x4"),
    "fp4x4_abs":       ("ABS",        1, "fp4x4"),
    "fp4x4_neg":       ("NEG",        1, "fp4x4"),
    "fp4x4_lane":      ("EXTRACT",    2, "fp4"),
    "fp4x4_extract":   ("EXTRACT",    2, "fp4"),
    "fp4x4_pack":      ("PACK_F16",   4, "fp4x4"),
    "fp4x4_splat":     ("SPLAT",      1, "fp4x4"),
    "f16_to_fp4":      ("F16_TO_FP4", 1, "fp4"),
    "fp4_from_f16":    ("F16_TO_FP4", 1, "fp4"),
    "fp4_to_f16":      ("FP4_TO_F16", -1, "f16"),
    "fp4_bits":        ("BITS",       1, "u16"),
    "fp4_from_bits":   ("FROM_BITS",  1, "fp4"),
    "fp4x4_bits":      ("BITS",       1, "u16"),
    "fp4x4_from_bits": ("FROM_BITS",  1, "fp4x4"),
}

# Hardware Fp4x4Accelerator opcode numbers (MMIO 0x003A FP4_CMD_STAT[3:0])
FP4_HW_OPCODES: Dict[str, int] = {
    "ADD":        0x0,
    "SUB":        0x1,
    "MUL":        0x2,
    "MIN":        0x3,
    "MAX":        0x4,
    "ABS":        0x5,
    "NEG":        0x6,
    "DOT":        0x7,
    "DOT_ACC":    0x8,
    "F16_TO_FP4": 0x9,
    "FP4_TO_F16": 0xA,
    "PACK_F16":   0xB,
    "EXTRACT":    0xC,
}

# Software fallback function names in lib/fp4_soft.a4
FP4_SOFT_FUNCS: Dict[str, str] = {
    "ADD":        "fp4x4_soft_add",
    "SUB":        "fp4x4_soft_sub",
    "MUL":        "fp4x4_soft_mul",
    "MIN":        "fp4x4_soft_min",
    "MAX":        "fp4x4_soft_max",
    "ABS":        "fp4x4_soft_abs",
    "NEG":        "fp4x4_soft_neg",
    "DOT":        "fp4x4_soft_dot",
    "DOT_ACC":    "fp4x4_soft_dot_acc",
    "F16_TO_FP4": "fp4_soft_from_f16",
    "FP4_TO_F16": "fp4_soft_to_f16",
    "PACK_F16":   "fp4x4_soft_pack",
    "EXTRACT":    "fp4x4_soft_extract",
}

class Token:
    def __init__(self, typ: str, val: str, line: int, col: int, filename: str):
        self.type = typ
        self.value = val
        self.line = line
        self.col = col
        self.filename = filename

    def __repr__(self):
        return f"Token({self.type}, {repr(self.value)}, L{self.line}:C{self.col})"

class CompilerError(Exception):
    def __init__(self, msg: str, tok: Optional[Token] = None, filename: str = "", line: int = 0):
        if tok:
            super().__init__(f"{tok.filename}:{tok.line}:{tok.col}: error: {msg}")
        elif filename and line:
            super().__init__(f"{filename}:{line}: error: {msg}")
        else:
            super().__init__(f"error: {msg}")

def tokenize(code: str, filename: str) -> List[Token]:
    tokens = []
    line_num = 1
    line_start = 0
    token_regex = "|".join(f"(?P<{pair[0]}>{pair[1]})" for pair in TOKEN_TYPES)
    compiled_re = re.compile(token_regex)

    for mo in compiled_re.finditer(code):
        typ = mo.lastgroup
        val = mo.group(typ)
        start = mo.start()
        col = start - line_start + 1
        num_newlines = val.count('\n')
        if num_newlines > 0:
            line_num += num_newlines
            line_start = mo.end() - (len(val) - val.rfind('\n') - 1)

        if typ == "WHITESPACE":
            continue
        elif typ == "COMMENT":
            tokens.append(Token("COMMENT", val, line_num - num_newlines, col, filename))
        elif typ == "IDENT":
            if val in KEYWORDS:
                tokens.append(Token(val.upper(), val, line_num - num_newlines, col, filename))
            else:
                tokens.append(Token("IDENT", val, line_num - num_newlines, col, filename))
        else:
            tokens.append(Token(typ, val, line_num - num_newlines, col, filename))

    tokens.append(Token("EOF", "", line_num, 1, filename))
    return tokens

# ==============================================================================
# AST Definitions
# ==============================================================================

class ASTNode:
    pass

class TypeDesc:
    def __init__(self, base_type: str, is_pointer: bool = False, array_size: Optional[int] = None,
                 is_func_ptr: bool = False, func_params: List['TypeDesc'] = None, func_ret: Optional['TypeDesc'] = None):
        self.base_type = base_type
        self.is_pointer = is_pointer
        self.array_size = array_size
        self.is_func_ptr = is_func_ptr
        self.func_params = func_params or []
        self.func_ret = func_ret

    def word_size(self, structs: Dict[str, 'StructDef']) -> int:
        if self.is_pointer or self.is_func_ptr:
            sz = 1
        elif self.base_type in ('u16', 'f16', 'fp4', 'fp4x4', 'fp8', 'fp8x2', 'bf16', 'chan'):
            sz = 1
        elif self.base_type == 'void':
            sz = 0
        elif self.base_type in structs:
            sz = structs[self.base_type].word_size
        else:
            sz = 1
        if self.array_size is not None:
            return sz * self.array_size
        return sz

    def __repr__(self):
        s = self.base_type
        if self.is_pointer:
            s += "*"
        if self.array_size is not None:
            s += f"[{self.array_size}]"
        return s

class StructDef:
    def __init__(self, name: str, fields: List[Tuple[str, TypeDesc, int]], structs: Optional[Dict[str, 'StructDef']] = None):
        self.name = name
        self.fields = fields
        self.word_size = sum(f[1].word_size(structs or {}) for f in fields)

class VarDecl(ASTNode):
    def __init__(self, name: str, typ: TypeDesc, init_expr: Optional[Any] = None,
                 address: Optional[int] = None, is_const: bool = False,
                 array_inits: Optional[List[Any]] = None):
        self.name = name
        self.typ = typ
        self.init_expr = init_expr
        self.address = address
        self.is_const = is_const
        self.array_inits = array_inits

class FunctionDef(ASTNode):
    def __init__(self, name: str, ret_type: TypeDesc, params: List[Tuple[str, TypeDesc]],
                 locals_decls: List[VarDecl], body: List[ASTNode], trap_vector: Optional[int] = None):
        self.name = name
        self.ret_type = ret_type
        self.params = params
        self.locals_decls = locals_decls
        self.body = body
        self.trap_vector = trap_vector  # 0..15 if bound via @ trap(N)

class AsmBlock(ASTNode):
    def __init__(self, asm_text: str):
        self.asm_text = asm_text

class TrapStmt(ASTNode):
    def __init__(self, vector_expr: Any, data_byte: int):
        self.vector_expr = vector_expr
        self.data_byte = data_byte

class IfStmt(ASTNode):
    def __init__(self, cond: Any, then_block: List[ASTNode], else_block: Optional[List[ASTNode]] = None):
        self.cond = cond
        self.then_block = then_block
        self.else_block = else_block

class WhileStmt(ASTNode):
    def __init__(self, cond: Any, body: List[ASTNode]):
        self.cond = cond
        self.body = body

class ForStmt(ASTNode):
    def __init__(self, init: Optional[ASTNode], cond: Optional[Any], step: Optional[ASTNode], body: List[ASTNode]):
        self.init = init
        self.cond = cond
        self.step = step
        self.body = body

class SwitchCase(ASTNode):
    def __init__(self, values: Optional[List[int]], body: List[ASTNode]):
        self.values = values  # None for default arm; list of 16-bit ints for case arm
        self.body = body

class SwitchStmt(ASTNode):
    def __init__(self, expr: Any, arms: List[SwitchCase]):
        self.expr = expr
        self.arms = arms

class ReturnStmt(ASTNode):
    def __init__(self, expr: Optional[Any] = None):
        self.expr = expr

class BreakStmt(ASTNode):
    pass

class ContinueStmt(ASTNode):
    pass

class AssignStmt(ASTNode):
    def __init__(self, target: Any, op: str, value: Any):
        self.target = target
        self.op = op
        self.value = value

class SetByteStmt(ASTNode):
    def __init__(self, base_expr: Any, index_expr: Any, val_expr: Any):
        self.base_expr = base_expr
        self.index_expr = index_expr
        self.val_expr = val_expr

class CallStmt(ASTNode):
    def __init__(self, call_expr: Any):
        self.call_expr = call_expr

class CommentNode(ASTNode):
    def __init__(self, text: str):
        self.text = text

class IncDecStmt(ASTNode):
    def __init__(self, target: Any, op: str, is_postfix: bool):
        self.target = target
        self.op = op
        self.is_postfix = is_postfix

# --- Expression Nodes ---

class Expr(ASTNode):
    pass

class IntLit(Expr):
    def __init__(self, val: int):
        self.val = val & 0xFFFF

class FloatLit(Expr):
    def __init__(self, bits: int, raw: str = ""):
        self.bits = bits & 0xFFFF
        self.raw = raw

class Fp4Lit(Expr):
    def __init__(self, bits: int, is_vec: bool = False):
        self.bits = (bits & 0xFFFF) if is_vec else (bits & 0x000F)
        self.is_vec = is_vec

class Fp4CtorExpr(Expr):
    """Runtime fp4(expr) or fp4x4(e0[, e1, e2, e3]) constructor."""
    def __init__(self, args: List[Expr], is_vec: bool = False):
        self.args = args
        self.is_vec = is_vec

class StrLit(Expr):
    def __init__(self, text: str, label: str = ""):
        self.text = text
        self.label = label

class VarRef(Expr):
    def __init__(self, name: str):
        self.name = name

class UnaryOp(Expr):
    def __init__(self, op: str, operand: Expr):
        self.op = op
        self.operand = operand

class BinaryOp(Expr):
    def __init__(self, op: str, lhs: Expr, rhs: Expr):
        self.op = op
        self.lhs = lhs
        self.rhs = rhs

class MemberAccess(Expr):
    def __init__(self, target: Expr, member: str, is_arrow: bool = False):
        self.target = target
        self.member = member
        self.is_arrow = is_arrow

class IndexAccess(Expr):
    def __init__(self, target: Expr, index: Expr):
        self.target = target
        self.index = index

class CallExpr(Expr):
    def __init__(self, callee: Expr, args: List[Expr]):
        self.callee = callee
        self.args = args

class GetByteExpr(Expr):
    def __init__(self, base_expr: Expr, index_expr: Expr):
        self.base_expr = base_expr
        self.index_expr = index_expr

# --- First-Class CSP Primitives (Track F.3) ---

class ChanCtorExpr(Expr):
    """chan(core_expr) -> core & 0xFF; mbox(core_expr) -> (core & 0xFF) | 0x8000."""
    def __init__(self, core_expr: Expr, is_mbox: bool = False):
        self.core_expr = core_expr
        self.is_mbox = is_mbox

class SendStmt(ASTNode):
    """send(ch_expr, val_expr); -> Hardware NoC TX_DATA or MBOX_SEND (Trap 14)."""
    def __init__(self, ch_expr: Expr, val_expr: Expr):
        self.ch_expr = ch_expr
        self.val_expr = val_expr

class RecvExpr(Expr):
    """recv(ch_expr) -> blocking Hardware NoC RX_DATA or MBOX_DATA pop."""
    def __init__(self, ch_expr: Expr):
        self.ch_expr = ch_expr

class SpawnExpr(Expr):
    """spawn(path_str) -> MR4OS SYS_SPAWN worker chan, or spawn(fn) -> fiber_spawn(fn)."""
    def __init__(self, arg_expr: Expr):
        self.arg_expr = arg_expr

class SelectCase(ASTNode):
    """Single guarded arm inside `select { ... }`: kind is 'recv' or 'send'."""
    def __init__(self, kind: str, ch_expr: Expr, val_expr: Optional[Expr],
                 target_lval: Optional[Expr], body: List[ASTNode]):
        self.kind = kind
        self.ch_expr = ch_expr
        self.val_expr = val_expr
        self.target_lval = target_lval
        self.body = body

class SelectStmt(ASTNode):
    """select { case [x =] recv(ch): ... case send(ch, v): ... [default: ...] }."""
    def __init__(self, cases: List[SelectCase], default_body: Optional[List[ASTNode]] = None):
        self.cases = cases
        self.default_body = default_body

# ==============================================================================
# Recursive Descent Parser
# ==============================================================================

class Parser:
    def __init__(self, tokens: List[Token], structs: Dict[str, StructDef], constants: Dict[str, int],
                 str_dedup: Optional[Dict[str, str]] = None, f16_constants: Optional[set] = None,
                 fp4_constants: Optional[set] = None, fp4x4_constants: Optional[set] = None,
                 type_aliases: Optional[Dict[str, TypeDesc]] = None,
                 import_cb: Optional[Any] = None, filepath: str = ""):
        self.tokens = tokens
        self.pos = 0
        self.structs = structs
        self.constants = constants
        self.type_aliases: Dict[str, TypeDesc] = type_aliases if type_aliases is not None else {}
        self.import_cb = import_cb
        self.filepath = filepath
        self.f16_constants: set = f16_constants if f16_constants is not None else set()
        self.fp4_constants: set = fp4_constants if fp4_constants is not None else set()
        self.fp4x4_constants: set = fp4x4_constants if fp4x4_constants is not None else set()
        self.string_literals: List[Tuple[str, str]] = []
        self.str_dedup: Dict[str, str] = str_dedup if str_dedup is not None else {}
        self.str_count = len(self.str_dedup)

    def cur(self) -> Token:
        return self.tokens[self.pos]

    def peek(self, offset: int = 1) -> Token:
        idx = self.pos + offset
        if idx < len(self.tokens):
            return self.tokens[idx]
        return self.tokens[-1]

    def match(self, *expected_types: str) -> bool:
        return self.cur().type in expected_types

    def consume(self, expected_type: str, msg: str = "") -> Token:
        tok = self.cur()
        if tok.type != expected_type:
            raise CompilerError(msg or f"Expected {expected_type}, got {tok.type} ('{tok.value}')", tok)
        self.pos += 1
        return tok

    def parse_program(self) -> List[ASTNode]:
        nodes = []
        while not self.match("EOF"):
            if self.match("COMMENT"):
                nodes.append(CommentNode(self.consume("COMMENT").value))
            elif self.match("TYPE"):
                self.parse_type_def()
            elif self.match("ENUM"):
                nodes.extend(self.parse_enum_def())
            elif self.match("CONST"):
                nodes.append(self.parse_const_decl())
            elif self.match("U16", "F16", "FP8", "FP8X2", "BF16", "VOID") or (self.match("CHAN", "FP4", "FP4X4") and self.peek(1).type != "LPAREN") or (self.match("IDENT") and (self.cur().value in self.structs or self.cur().value in self.type_aliases or self.peek(1).type in ("IDENT", "STAR"))) or self.match("FUNC"):
                node = self.parse_top_level_decl()
                if node:
                    nodes.append(node)
            elif self.match("IMPORT"):
                self.consume("IMPORT")
                should_import = True
                if self.match("LBRACKET"):
                    self.consume("LBRACKET")
                    neg = False
                    if self.match("NOT") and self.peek(1).type in ("IDENT", "INT_LIT") and self.peek(2).type == "RBRACKET":
                        self.consume("NOT")
                        neg = True
                    if self.match("IDENT") and self.peek(1).type == "RBRACKET":
                        cname = self.consume("IDENT").value
                        cval = self.constants.get(cname, 0)
                    elif self.match("INT_LIT") and self.peek(1).type == "RBRACKET":
                        cval = int(self.consume("INT_LIT").value, 0) & 0xFFFF
                    else:
                        cond_expr = self.parse_expr()
                        cval = self.eval_import_cond_expr(cond_expr)
                    self.consume("RBRACKET")
                    should_import = (cval == 0) if neg else (cval != 0)
                imp_tok = self.consume("STR_LIT")
                self.consume("SEMI")
                if should_import and self.import_cb is not None:
                    nodes.extend(self.import_cb(imp_tok.value[1:-1], self.filepath))
            else:
                raise CompilerError(f"Unexpected token at top level: {self.cur().value}", self.cur())
        return nodes

    def parse_type_def(self):
        self.consume("TYPE")
        name_tok = self.consume("IDENT", "Expected type name after 'type'")
        if self.match("ASSIGN"):
            # `type Alias = TargetType;` (typedef alias)
            self.consume("ASSIGN")
            target = self.parse_type()
            self.consume("SEMI")
            self.type_aliases[name_tok.value] = target
            return
        self.consume("LBRACE")
        fields = []
        offset = 0
        while not self.match("RBRACE"):
            if self.match("COMMENT"):
                self.consume("COMMENT")
                continue
            ftype = self.parse_type()
            fname_tok = self.consume("IDENT")
            if self.match("LBRACKET"):
                self.consume("LBRACKET")
                size_expr = self.parse_expr()
                self.consume("RBRACKET")
                sz = self.eval_const(size_expr)
                ftype.array_size = sz
            self.consume("SEMI")
            fields.append((fname_tok.value, ftype, offset))
            offset += ftype.word_size(self.structs)
        self.consume("RBRACE")
        self.consume("SEMI")
        self.structs[name_tok.value] = StructDef(name_tok.value, fields, self.structs)

    def parse_enum_def(self) -> List[VarDecl]:
        self.consume("ENUM")
        if self.match("IDENT"):
            enum_name = self.consume("IDENT").value
            self.type_aliases[enum_name] = TypeDesc("u16")
        self.consume("LBRACE")
        decls: List[VarDecl] = []
        next_val = 0
        while not self.match("RBRACE"):
            if self.match("COMMENT"):
                self.consume("COMMENT")
                continue
            item_tok = self.consume("IDENT", "Expected enumerator name in enum")
            if self.match("ASSIGN"):
                self.consume("ASSIGN")
                next_val = self.eval_const(self.parse_expr()) & 0xFFFF
            self.constants[item_tok.value] = next_val
            decls.append(VarDecl(item_tok.value, TypeDesc("u16"), IntLit(next_val), is_const=True))
            next_val = (next_val + 1) & 0xFFFF
            if self.match("COMMA"):
                self.consume("COMMA")
            else:
                break
        self.consume("RBRACE")
        self.consume("SEMI")
        return decls

    def parse_const_decl(self) -> VarDecl:
        self.consume("CONST")
        typ = self.parse_type()
        name_tok = self.consume("IDENT")
        if self.match("LBRACKET"):
            # `const <type> NAME[N] = { ... };` -> ROM/.rodata lookup table (0 BSS)
            self.consume("LBRACKET")
            arr_size = None
            if not self.match("RBRACKET"):
                arr_size = self.eval_const(self.parse_expr())
            self.consume("RBRACKET")
            self.consume("ASSIGN", "const array requires '= { ... }' initializer")
            self.consume("LBRACE", "const array initializer must be enclosed in '{ ... }'")
            array_inits = []
            while not self.match("RBRACE"):
                if self.match("COMMENT"):
                    self.consume("COMMENT")
                    continue
                array_inits.append(self.parse_expr())
                if self.match("COMMA"):
                    self.consume("COMMA")
                else:
                    break
            self.consume("RBRACE")
            self.consume("SEMI")
            if arr_size is None:
                arr_size = len(array_inits)
            if arr_size == 0:
                raise CompilerError(f"const array '{name_tok.value}' cannot have zero length", name_tok)
            if len(array_inits) > arr_size:
                raise CompilerError(
                    f"const array '{name_tok.value}' has {len(array_inits)} initializers for size {arr_size}",
                    name_tok,
                )
            typ.array_size = arr_size
            return VarDecl(name_tok.value, typ, array_inits=array_inits, is_const=True)
        self.consume("ASSIGN")
        init_expr = self.parse_expr()
        self.consume("SEMI")
        if typ.base_type == "f16" and not typ.is_pointer:
            val = self.eval_const_f16(init_expr)
            self.constants[name_tok.value] = val
            self.f16_constants.add(name_tok.value)
            return VarDecl(name_tok.value, typ, FloatLit(val, name_tok.value), is_const=True)
        if typ.base_type == "fp4" and not typ.is_pointer:
            val = self.eval_const_fp4(init_expr)
            self.constants[name_tok.value] = val
            self.fp4_constants.add(name_tok.value)
            return VarDecl(name_tok.value, typ, Fp4Lit(val, is_vec=False), is_const=True)
        if typ.base_type == "fp4x4" and not typ.is_pointer:
            val = self.eval_const_fp4x4(init_expr)
            self.constants[name_tok.value] = val
            self.fp4x4_constants.add(name_tok.value)
            return VarDecl(name_tok.value, typ, Fp4Lit(val, is_vec=True), is_const=True)
        val = self.eval_const(init_expr)
        self.constants[name_tok.value] = val
        return VarDecl(name_tok.value, typ, IntLit(val), is_const=True)

    def parse_type(self) -> TypeDesc:
        if self.match("FUNC"):
            self.consume("FUNC")
            self.consume("LPAREN")
            param_types = []
            if not self.match("RPAREN"):
                if self.match("VOID") and self.peek(1).type == "RPAREN":
                    self.consume("VOID")
                else:
                    while True:
                        param_types.append(self.parse_type())
                        if self.match("COMMA"):
                            self.consume("COMMA")
                        else:
                            break
            self.consume("RPAREN")
            self.consume("COLON")
            ret_type = self.parse_type()
            return TypeDesc("func", is_func_ptr=True, func_params=param_types, func_ret=ret_type)

        base = "u16"
        if self.match("U16"):
            self.consume("U16")
            base = "u16"
        elif self.match("F16"):
            self.consume("F16")
            base = "f16"
        elif self.match("FP4"):
            self.consume("FP4")
            base = "fp4"
        elif self.match("FP4X4"):
            self.consume("FP4X4")
            base = "fp4x4"
        elif self.match("FP8"):
            self.consume("FP8")
            base = "fp8"
        elif self.match("FP8X2"):
            self.consume("FP8X2")
            base = "fp8x2"
        elif self.match("BF16"):
            self.consume("BF16")
            base = "bf16"
        elif self.match("CHAN"):
            self.consume("CHAN")
            base = "chan"
        elif self.match("VOID"):
            self.consume("VOID")
            base = "void"
        elif self.match("IDENT") and self.cur().value in self.type_aliases:
            alias_td = self.type_aliases[self.consume("IDENT").value]
            is_ptr = alias_td.is_pointer
            if self.match("STAR"):
                self.consume("STAR")
                is_ptr = True
            return TypeDesc(
                alias_td.base_type,
                is_pointer=is_ptr,
                array_size=alias_td.array_size,
                is_func_ptr=alias_td.is_func_ptr,
                func_params=alias_td.func_params,
                func_ret=alias_td.func_ret,
            )
        elif self.match("IDENT") and (self.cur().value in self.structs or self.peek(1).type in ("IDENT", "STAR")):
            base = self.consume("IDENT").value
        else:
            raise CompilerError(f"Expected type specifier, got {self.cur().value}", self.cur())

        is_ptr = False
        if self.match("STAR"):
            self.consume("STAR")
            is_ptr = True
        return TypeDesc(base, is_pointer=is_ptr)

    def parse_top_level_decl(self) -> Optional[ASTNode]:
        typ = self.parse_type()

        if typ.is_func_ptr:
            if self.match("STAR"):
                self.consume("STAR")
            name_tok = self.consume("IDENT")
            init_expr = None
            if self.match("ASSIGN"):
                self.consume("ASSIGN")
                init_expr = self.parse_expr()
            self.consume("SEMI")
            return VarDecl(name_tok.value, typ, init_expr)

        name_tok = self.consume("IDENT")

        if self.match("LPAREN"):
            return self.parse_function(typ, name_tok.value)

        return self.parse_var_decl_tail(typ, name_tok.value)

    def parse_var_decl_tail(self, typ: TypeDesc, name: str) -> VarDecl:
        arr_size = None
        array_inits = None
        addr = None
        init_expr = None

        if self.match("LBRACKET"):
            self.consume("LBRACKET")
            if not self.match("RBRACKET"):
                sz_expr = self.parse_expr()
                arr_size = self.eval_const(sz_expr)
            self.consume("RBRACKET")
            typ.array_size = arr_size

        if self.match("AT"):
            self.consume("AT")
            addr_expr = self.parse_expr()
            addr = self.eval_const(addr_expr)

        if self.match("ASSIGN"):
            self.consume("ASSIGN")
            if self.match("LBRACE"):
                self.consume("LBRACE")
                array_inits = []
                while not self.match("RBRACE"):
                    array_inits.append(self.parse_expr())
                    if self.match("COMMA"):
                        self.consume("COMMA")
                    else:
                        break
                self.consume("RBRACE")
                if typ.array_size is None:
                    typ.array_size = len(array_inits)
            else:
                init_expr = self.parse_expr()

        self.consume("SEMI")
        return VarDecl(name, typ, init_expr=init_expr, address=addr, array_inits=array_inits)

    def parse_function(self, ret_type: TypeDesc, name: str) -> FunctionDef:
        self.consume("LPAREN")
        params = []
        if self.match("VOID") and self.peek(1).type == "RPAREN":
            self.consume("VOID")
        elif not self.match("RPAREN"):
            while True:
                ptyp = self.parse_type()
                pname_tok = self.consume("IDENT")
                if self.match("LBRACKET"):
                    self.consume("LBRACKET")
                    self.consume("RBRACKET")
                    ptyp.is_pointer = True
                params.append((pname_tok.value, ptyp))
                if self.match("COMMA"):
                    self.consume("COMMA")
                else:
                    break
        self.consume("RPAREN")

        trap_vec = None
        if self.match("AT"):
            self.consume("AT")
            self.consume("TRAP", "Expected 'trap' after '@' in function attribute")
            self.consume("LPAREN")
            vec_expr = self.parse_expr()
            self.consume("RPAREN")
            trap_vec = self.eval_const(vec_expr)
            if trap_vec < 0 or trap_vec > 15:
                raise CompilerError(f"Trap vector must be between 0 and 15, got {trap_vec}", self.cur())
            if params:
                raise CompilerError(f"Trap routine '{name}' cannot take parameters", self.cur())
            if ret_type.base_type != "void" or ret_type.is_pointer:
                raise CompilerError(f"Trap routine '{name}' must return void", self.cur())

        self.consume("LBRACE")

        locals_decls = []
        body = []

        while not self.match("RBRACE"):
            if self.match("COMMENT"):
                body.append(CommentNode(self.consume("COMMENT").value))
                continue
            if self.is_decl_start():
                dtyp = self.parse_type()
                if dtyp.is_func_ptr:
                    if self.match("STAR"):
                        self.consume("STAR")
                    dname_tok = self.consume("IDENT")
                    init_expr = None
                    if self.match("ASSIGN"):
                        self.consume("ASSIGN")
                        init_expr = self.parse_expr()
                    self.consume("SEMI")
                    decl = VarDecl(dname_tok.value, dtyp, init_expr)
                else:
                    dname_tok = self.consume("IDENT")
                    decl = self.parse_var_decl_tail(dtyp, dname_tok.value)
                locals_decls.append(decl)
            else:
                body.append(self.parse_stmt())

        self.consume("RBRACE")
        return FunctionDef(name, ret_type, params, locals_decls, body, trap_vector=trap_vec)

    def is_decl_start(self) -> bool:
        if self.match("U16", "F16", "VOID", "FUNC"):
            return True
        if self.match("FP8", "FP8X2", "BF16"):
            return True
        if self.match("CHAN", "FP4", "FP4X4") and self.peek(1).type != "LPAREN":
            return True
        if self.match("IDENT") and (self.cur().value in self.structs or self.cur().value in self.type_aliases or self.peek(1).type in ("IDENT", "STAR")):
            return True
        return False

    def parse_stmt(self) -> ASTNode:
        if self.match("COMMENT"):
            return CommentNode(self.consume("COMMENT").value)
        if self.match("IF"):
            return self.parse_if()
        if self.match("WHILE"):
            return self.parse_while()
        if self.match("FOR"):
            return self.parse_for()
        if self.match("SWITCH"):
            return self.parse_switch()
        if self.match("RETURN"):
            return self.parse_return()
        if self.match("BREAK"):
            self.consume("BREAK")
            self.consume("SEMI")
            return BreakStmt()
        if self.match("CONTINUE"):
            self.consume("CONTINUE")
            self.consume("SEMI")
            return ContinueStmt()
        if self.match("ASM"):
            return self.parse_asm()
        if self.match("TRAP"):
            return self.parse_trap()
        if self.match("SETBYTE"):
            return self.parse_setbyte()
        if self.match("SEND"):
            return self.parse_send_stmt()
        if self.match("SELECT"):
            return self.parse_select()

        if self.match("INC", "DEC"):
            op_tok = self.consume(self.cur().type)
            target = self.parse_unary_or_postfix()
            self.consume("SEMI")
            return IncDecStmt(target, op_tok.value, is_postfix=False)

        expr = self.parse_unary_or_postfix()

        if self.match("INC", "DEC"):
            op_tok = self.consume(self.cur().type)
            self.consume("SEMI")
            return IncDecStmt(expr, op_tok.value, is_postfix=True)

        assign_ops = ["ASSIGN", "ADD_ASSIGN", "SUB_ASSIGN", "MUL_ASSIGN", "DIV_ASSIGN",
                      "MOD_ASSIGN", "AND_ASSIGN", "OR_ASSIGN", "XOR_ASSIGN", "SHL_ASSIGN", "SHR_ASSIGN"]
        if self.match(*assign_ops):
            op_tok = self.consume(self.cur().type)
            val_expr = self.parse_expr()
            self.consume("SEMI")
            return AssignStmt(expr, op_tok.value, val_expr)

        if isinstance(expr, (CallExpr, RecvExpr, SpawnExpr)):
            self.consume("SEMI")
            return CallStmt(expr)

        raise CompilerError(f"Invalid statement expression: {expr}", self.cur())

    def _parse_simple_stmt_no_semi(self) -> ASTNode:
        if self.match("INC", "DEC"):
            op_tok = self.consume(self.cur().type)
            target = self.parse_unary_or_postfix()
            return IncDecStmt(target, op_tok.value, is_postfix=False)
        expr = self.parse_unary_or_postfix()
        if self.match("INC", "DEC"):
            op_tok = self.consume(self.cur().type)
            return IncDecStmt(expr, op_tok.value, is_postfix=True)
        assign_ops = ["ASSIGN", "ADD_ASSIGN", "SUB_ASSIGN", "MUL_ASSIGN", "DIV_ASSIGN",
                      "MOD_ASSIGN", "AND_ASSIGN", "OR_ASSIGN", "XOR_ASSIGN", "SHL_ASSIGN", "SHR_ASSIGN"]
        if self.match(*assign_ops):
            op_tok = self.consume(self.cur().type)
            val_expr = self.parse_expr()
            return AssignStmt(expr, op_tok.value, val_expr)
        if isinstance(expr, (CallExpr, RecvExpr, SpawnExpr)):
            return CallStmt(expr)
        raise CompilerError(f"Invalid for-loop clause expression: {expr}", self.cur())

    def parse_for(self) -> ForStmt:
        self.consume("FOR")
        self.consume("LPAREN")
        init_stmt: Optional[ASTNode] = None
        if not self.match("SEMI"):
            init_stmt = self._parse_simple_stmt_no_semi()
        self.consume("SEMI")
        cond_expr: Optional[Expr] = None
        if not self.match("SEMI"):
            cond_expr = self.parse_expr()
        self.consume("SEMI")
        step_stmt: Optional[ASTNode] = None
        if not self.match("RPAREN"):
            step_stmt = self._parse_simple_stmt_no_semi()
        self.consume("RPAREN")
        self.consume("LBRACE")
        body: List[ASTNode] = []
        while not self.match("RBRACE"):
            body.append(self.parse_stmt())
        self.consume("RBRACE")
        return ForStmt(init_stmt, cond_expr, step_stmt, body)

    def parse_switch(self) -> SwitchStmt:
        self.consume("SWITCH")
        self.consume("LPAREN")
        expr = self.parse_expr()
        self.consume("RPAREN")
        self.consume("LBRACE")
        arms: List[SwitchCase] = []
        seen_vals: set = set()
        seen_default = False
        while not self.match("RBRACE"):
            if self.match("COMMENT"):
                self.consume("COMMENT")
                continue
            if self.match("CASE"):
                if seen_default:
                    raise CompilerError("default arm must be last in switch", self.cur())
                self.consume("CASE")
                vals: List[int] = []
                while True:
                    k_tok = self.cur()
                    k = self.eval_const(self.parse_expr()) & 0xFFFF
                    if k in seen_vals:
                        raise CompilerError(f"Duplicate case value {k} (0x{k:04X}) in switch", k_tok)
                    seen_vals.add(k)
                    vals.append(k)
                    if self.match("COMMA"):
                        self.consume("COMMA")
                    else:
                        break
                self.consume("COLON")
                body = self._parse_select_arm_body()
                arms.append(SwitchCase(vals, body))
            elif self.match("DEFAULT"):
                if seen_default:
                    raise CompilerError("Duplicate 'default' arm in switch", self.cur())
                seen_default = True
                self.consume("DEFAULT")
                self.consume("COLON")
                body = self._parse_select_arm_body()
                arms.append(SwitchCase(None, body))
            else:
                raise CompilerError(f"Expected 'case' or 'default' in switch, got '{self.cur().value}'", self.cur())
        self.consume("RBRACE")
        return SwitchStmt(expr, arms)

    def parse_send_stmt(self) -> SendStmt:
        self.consume("SEND")
        self.consume("LPAREN")
        ch_expr = self.parse_expr()
        self.consume("COMMA")
        val_expr = self.parse_expr()
        self.consume("RPAREN")
        self.consume("SEMI")
        return SendStmt(ch_expr, val_expr)

    def _parse_select_arm_body(self) -> List[ASTNode]:
        body: List[ASTNode] = []
        if self.match("LBRACE"):
            self.consume("LBRACE")
            while not self.match("RBRACE"):
                body.append(self.parse_stmt())
            self.consume("RBRACE")
        else:
            while not self.match("CASE", "DEFAULT", "RBRACE", "EOF"):
                body.append(self.parse_stmt())
        return body

    def parse_select(self) -> SelectStmt:
        self.consume("SELECT")
        self.consume("LBRACE")
        cases: List[SelectCase] = []
        default_body: Optional[List[ASTNode]] = None

        while not self.match("RBRACE"):
            if self.match("COMMENT"):
                self.consume("COMMENT")
                continue
            if self.match("CASE"):
                self.consume("CASE")
                if self.match("SEND"):
                    self.consume("SEND")
                    self.consume("LPAREN")
                    ch_expr = self.parse_expr()
                    self.consume("COMMA")
                    val_expr = self.parse_expr()
                    self.consume("RPAREN")
                    self.consume("COLON")
                    body = self._parse_select_arm_body()
                    cases.append(SelectCase("send", ch_expr, val_expr, None, body))
                elif self.match("RECV"):
                    self.consume("RECV")
                    self.consume("LPAREN")
                    ch_expr = self.parse_expr()
                    self.consume("RPAREN")
                    self.consume("COLON")
                    body = self._parse_select_arm_body()
                    cases.append(SelectCase("recv", ch_expr, None, None, body))
                else:
                    # `case lval = recv(ch_expr):`
                    target_lval = self.parse_unary_or_postfix()
                    self.consume("ASSIGN", "Expected '=' before recv(...) in select case")
                    self.consume("RECV", "Expected recv(...) after '=' in select case")
                    self.consume("LPAREN")
                    ch_expr = self.parse_expr()
                    self.consume("RPAREN")
                    self.consume("COLON")
                    body = self._parse_select_arm_body()
                    cases.append(SelectCase("recv", ch_expr, None, target_lval, body))
            elif self.match("DEFAULT"):
                if default_body is not None:
                    raise CompilerError("Duplicate 'default' branch in select", self.cur())
                self.consume("DEFAULT")
                self.consume("COLON")
                default_body = self._parse_select_arm_body()
            else:
                raise CompilerError(
                    f"Expected 'case' or 'default' inside select, got '{self.cur().value}'",
                    self.cur(),
                )
        self.consume("RBRACE")
        if not cases and default_body is None:
            raise CompilerError("Empty select statement", self.cur())
        return SelectStmt(cases, default_body)

    def parse_if(self) -> IfStmt:
        self.consume("IF")
        self.consume("LPAREN")
        cond = self.parse_expr()
        self.consume("RPAREN")
        self.consume("LBRACE")
        then_block = []
        while not self.match("RBRACE"):
            then_block.append(self.parse_stmt())
        self.consume("RBRACE")

        else_block = None
        if self.match("ELSE"):
            self.consume("ELSE")
            if self.match("IF"):
                else_block = [self.parse_if()]
            else:
                self.consume("LBRACE")
                else_block = []
                while not self.match("RBRACE"):
                    else_block.append(self.parse_stmt())
                self.consume("RBRACE")
        return IfStmt(cond, then_block, else_block)

    def parse_while(self) -> WhileStmt:
        self.consume("WHILE")
        self.consume("LPAREN")
        cond = self.parse_expr()
        self.consume("RPAREN")
        self.consume("LBRACE")
        body = []
        while not self.match("RBRACE"):
            body.append(self.parse_stmt())
        self.consume("RBRACE")
        return WhileStmt(cond, body)

    def parse_return(self) -> ReturnStmt:
        self.consume("RETURN")
        expr = None
        if not self.match("SEMI"):
            expr = self.parse_expr()
        self.consume("SEMI")
        return ReturnStmt(expr)

    def parse_asm(self) -> AsmBlock:
        self.consume("ASM")
        self.consume("LBRACE")
        stmts = []
        cur_parts = []
        line_starters = {
            "NOP", "LD", "ADD", "SUB", "OR", "XOR", "AND",
            "SHIFT.L", "SHIFT.R", "SHIFT.AR", "XCHG", "XCHGALL",
            "ROT.L", "ROT.R", "INC", "DEC",
            "JMP.Z", "JMP.M", "JMP", "LINK", "PUSH8", "TRAP",
            "APUSH", "APOP", "RPUSH", "RPOP", "RCALL", "RRET",
            "PUSHALL", "POPALL", "SWAP", "LD0", "NOT", "NEG",
            "BYTE_GET_LO", "BYTE_GET_HI", "PUTC", "GETC",
            "START_PROGRAM", "LOAD16",
            ".ORG", ".DEFINE", ".WORD", ".BYTE", ".ASCIZ", ".ALIGN"
        }
        while not self.match("RBRACE"):
            tok = self.tokens[self.pos]
            self.pos += 1
            if tok.type == "COMMENT":
                continue
            u = tok.value.upper()
            if u in line_starters and cur_parts:
                stmts.append(" ".join(cur_parts).replace("( ", "(").replace(" )", ")"))
                cur_parts = [tok.value]
            elif tok.type == "COMMA" and cur_parts:
                cur_parts[-1] = cur_parts[-1] + ","
            else:
                cur_parts.append(tok.value)
        if cur_parts:
            stmts.append(" ".join(cur_parts).replace("( ", "(").replace(" )", ")"))
        self.consume("RBRACE")
        return AsmBlock("\n".join(stmts))
    def parse_trap(self) -> TrapStmt:
        self.consume("TRAP")
        self.consume("LPAREN")
        vec_expr = self.parse_expr()
        data_byte = 0
        if self.match("COMMA"):
            self.consume("COMMA")
            data_expr = self.parse_expr()
            data_byte = self.eval_const(data_expr) & 0xFF
        self.consume("RPAREN")
        self.consume("SEMI")
        return TrapStmt(vec_expr, data_byte)

    def parse_setbyte(self) -> SetByteStmt:
        self.consume("SETBYTE")
        self.consume("LPAREN")
        base = self.parse_expr()
        self.consume("COMMA")
        idx = self.parse_expr()
        self.consume("COMMA")
        val = self.parse_expr()
        self.consume("RPAREN")
        self.consume("SEMI")
        return SetByteStmt(base, idx, val)

    def parse_expr(self) -> Expr:
        return self.parse_logical_or()

    def parse_logical_or(self) -> Expr:
        lhs = self.parse_logical_and()
        while self.match("LOG_OR"):
            op = self.consume("LOG_OR").value
            rhs = self.parse_logical_and()
            lhs = BinaryOp(op, lhs, rhs)
        return lhs

    def parse_logical_and(self) -> Expr:
        lhs = self.parse_bitwise_or()
        while self.match("LOG_AND"):
            op = self.consume("LOG_AND").value
            rhs = self.parse_bitwise_or()
            lhs = BinaryOp(op, lhs, rhs)
        return lhs

    def parse_bitwise_or(self) -> Expr:
        lhs = self.parse_bitwise_xor()
        while self.match("PIPE"):
            op = self.consume("PIPE").value
            rhs = self.parse_bitwise_xor()
            lhs = BinaryOp(op, lhs, rhs)
        return lhs

    def parse_bitwise_xor(self) -> Expr:
        lhs = self.parse_bitwise_and()
        while self.match("CARET"):
            op = self.consume("CARET").value
            rhs = self.parse_bitwise_and()
            lhs = BinaryOp(op, lhs, rhs)
        return lhs

    def parse_bitwise_and(self) -> Expr:
        lhs = self.parse_equality()
        while self.match("AMP"):
            op = self.consume("AMP").value
            rhs = self.parse_equality()
            lhs = BinaryOp(op, lhs, rhs)
        return lhs

    def parse_equality(self) -> Expr:
        lhs = self.parse_relational()
        while self.match("EQ", "NE"):
            op = self.consume(self.cur().type).value
            rhs = self.parse_relational()
            lhs = BinaryOp(op, lhs, rhs)
        return lhs

    def parse_relational(self) -> Expr:
        lhs = self.parse_shift()
        while self.match("LT", "GT", "LE", "GE"):
            op = self.consume(self.cur().type).value
            rhs = self.parse_shift()
            lhs = BinaryOp(op, lhs, rhs)
        return lhs

    def parse_shift(self) -> Expr:
        lhs = self.parse_additive()
        while self.match("SHL", "SHR"):
            op = self.consume(self.cur().type).value
            rhs = self.parse_additive()
            lhs = BinaryOp(op, lhs, rhs)
        return lhs

    def parse_additive(self) -> Expr:
        lhs = self.parse_multiplicative()
        while self.match("PLUS", "MINUS"):
            op = self.consume(self.cur().type).value
            rhs = self.parse_multiplicative()
            lhs = BinaryOp(op, lhs, rhs)
        return lhs

    def parse_multiplicative(self) -> Expr:
        lhs = self.parse_unary_or_postfix()
        while self.match("STAR", "SLASH", "PERCENT"):
            op = self.consume(self.cur().type).value
            rhs = self.parse_unary_or_postfix()
            lhs = BinaryOp(op, lhs, rhs)
        return lhs

    def parse_unary_or_postfix(self) -> Expr:
        if self.match("MINUS", "TILDE", "BANG", "STAR", "AMP"):
            op_tok = self.consume(self.cur().type)
            operand = self.parse_unary_or_postfix()
            return UnaryOp(op_tok.value, operand)

        expr = self.parse_primary()
        while True:
            if self.match("LBRACKET"):
                self.consume("LBRACKET")
                idx = self.parse_expr()
                self.consume("RBRACKET")
                expr = IndexAccess(expr, idx)
            elif self.match("DOT"):
                self.consume("DOT")
                mem_tok = self.consume("IDENT")
                expr = MemberAccess(expr, mem_tok.value, is_arrow=False)
            elif self.match("ARROW"):
                self.consume("ARROW")
                mem_tok = self.consume("IDENT")
                expr = MemberAccess(expr, mem_tok.value, is_arrow=True)
            elif self.match("LPAREN"):
                self.consume("LPAREN")
                args = []
                if not self.match("RPAREN"):
                    while True:
                        args.append(self.parse_expr())
                        if self.match("COMMA"):
                            self.consume("COMMA")
                        else:
                            break
                self.consume("RPAREN")
                expr = CallExpr(expr, args)
            else:
                break
        return expr

    def parse_primary(self) -> Expr:
        if self.match("GETBYTE"):
            self.consume("GETBYTE")
            self.consume("LPAREN")
            b_expr = self.parse_expr()
            self.consume("COMMA")
            i_expr = self.parse_expr()
            self.consume("RPAREN")
            return GetByteExpr(b_expr, i_expr)

        if self.match("SIZEOF"):
            self.consume("SIZEOF")
            self.consume("LPAREN")
            typ = self.parse_type()
            self.consume("RPAREN")
            return IntLit(typ.word_size(self.structs))

        if self.match("CHAN") and self.peek(1).type == "LPAREN":
            self.consume("CHAN")
            self.consume("LPAREN")
            c_expr = self.parse_expr()
            self.consume("RPAREN")
            return ChanCtorExpr(c_expr, is_mbox=False)

        if self.match("FP4") and self.peek(1).type == "LPAREN":
            self.consume("FP4")
            self.consume("LPAREN")
            arg = self.parse_expr()
            self.consume("RPAREN")
            try:
                return Fp4Lit(self.eval_const_fp4(arg), is_vec=False)
            except CompilerError:
                return Fp4CtorExpr([arg], is_vec=False)

        if self.match("FP4X4") and self.peek(1).type == "LPAREN":
            self.consume("FP4X4")
            self.consume("LPAREN")
            args = [self.parse_expr()]
            while self.match("COMMA"):
                self.consume("COMMA")
                args.append(self.parse_expr())
            self.consume("RPAREN")
            if len(args) not in (1, 4):
                raise CompilerError(f"fp4x4(...) expects 1 (splat) or 4 lane arguments, got {len(args)}")
            try:
                if len(args) == 1:
                    n = self.eval_const_fp4(args[0]) & 0xF
                    return Fp4Lit(n | (n << 4) | (n << 8) | (n << 12), is_vec=True)
                n0 = self.eval_const_fp4(args[0]) & 0xF
                n1 = self.eval_const_fp4(args[1]) & 0xF
                n2 = self.eval_const_fp4(args[2]) & 0xF
                n3 = self.eval_const_fp4(args[3]) & 0xF
                return Fp4Lit(n0 | (n1 << 4) | (n2 << 8) | (n3 << 12), is_vec=True)
            except CompilerError:
                return Fp4CtorExpr(args, is_vec=True)

        if self.match("MBOX"):
            self.consume("MBOX")
            self.consume("LPAREN")
            c_expr = self.parse_expr()
            self.consume("RPAREN")
            return ChanCtorExpr(c_expr, is_mbox=True)

        if self.match("RECV"):
            self.consume("RECV")
            self.consume("LPAREN")
            ch_expr = self.parse_expr()
            self.consume("RPAREN")
            return RecvExpr(ch_expr)

        if self.match("SPAWN"):
            self.consume("SPAWN")
            self.consume("LPAREN")
            arg_expr = self.parse_expr()
            self.consume("RPAREN")
            return SpawnExpr(arg_expr)

        if self.match("TRUE"):
            self.consume("TRUE")
            return IntLit(1)
        if self.match("FALSE"):
            self.consume("FALSE")
            return IntLit(0)

        if self.match("FLOAT_LIT"):
            ftok = self.consume("FLOAT_LIT")
            return FloatLit(float_to_fp16_bits(float(ftok.value)), ftok.value)
        if self.match("DEC_LIT"):
            v = int(self.consume("DEC_LIT").value, 10)
            return IntLit(v)
        if self.match("HEX_LIT"):
            v = int(self.consume("HEX_LIT").value, 16)
            return IntLit(v)
        if self.match("BIN_LIT"):
            v = int(self.consume("BIN_LIT").value, 2)
            return IntLit(v)
        if self.match("CHAR_LIT"):
            s = self.consume("CHAR_LIT").value[1:-1]
            return IntLit(ord(s.encode().decode('unicode_escape')[0]))
        if self.match("STR_LIT"):
            s = self.consume("STR_LIT").value[1:-1]
            if s in self.str_dedup:
                return StrLit(s, label=self.str_dedup[s])
            lbl = f"_str_lit_{len(self.string_literals)}"
            self.str_dedup[s] = lbl
            self.string_literals.append((lbl, s))
            return StrLit(s, label=lbl)

        if self.match("IDENT"):
            name = self.consume("IDENT").value
            if name in self.constants:
                if name in self.f16_constants:
                    return FloatLit(self.constants[name], name)
                if name in self.fp4_constants:
                    return Fp4Lit(self.constants[name], is_vec=False)
                if name in self.fp4x4_constants:
                    return Fp4Lit(self.constants[name], is_vec=True)
                return IntLit(self.constants[name])
            return VarRef(name)

        if self.match("LPAREN"):
            self.consume("LPAREN")
            e = self.parse_expr()
            self.consume("RPAREN")
            return e

        raise CompilerError(f"Unexpected token in expression: {self.cur().value}", self.cur())

    def eval_const_f16(self, node: Any) -> int:
        if isinstance(node, FloatLit):
            return node.bits & 0xFFFF
        if isinstance(node, IntLit):
            return float_to_fp16_bits(float(node.val))
        if isinstance(node, VarRef) and node.name in self.constants:
            if node.name in self.f16_constants:
                return self.constants[node.name] & 0xFFFF
            return float_to_fp16_bits(float(self.constants[node.name]))
        if isinstance(node, UnaryOp) and node.op == "-":
            return (self.eval_const_f16(node.operand) ^ 0x8000) & 0xFFFF
        raise CompilerError(f"Expression is not an f16 constant: {node}")

    def eval_const_fp4(self, node: Any) -> int:
        if isinstance(node, Fp4Lit) and not node.is_vec:
            return node.bits & 0xF
        if isinstance(node, FloatLit):
            return f16_bits_to_fp4_bits(node.bits)
        if isinstance(node, IntLit):
            return float_to_fp4_bits(float(node.val))
        if isinstance(node, VarRef) and node.name in self.constants:
            if node.name in self.fp4_constants:
                return self.constants[node.name] & 0xF
            if node.name in self.f16_constants:
                return f16_bits_to_fp4_bits(self.constants[node.name])
            return float_to_fp4_bits(float(self.constants[node.name]))
        if isinstance(node, UnaryOp) and node.op == "-":
            return (self.eval_const_fp4(node.operand) ^ 0x8) & 0xF
        raise CompilerError(f"Expression is not an fp4 constant: {node}")

    def eval_const_fp4x4(self, node: Any) -> int:
        if isinstance(node, Fp4Lit) and node.is_vec:
            return node.bits & 0xFFFF
        if isinstance(node, IntLit):
            return node.val & 0xFFFF
        if isinstance(node, VarRef) and node.name in self.constants:
            return self.constants[node.name] & 0xFFFF
        if isinstance(node, UnaryOp) and node.op == "-":
            return (self.eval_const_fp4x4(node.operand) ^ 0x8888) & 0xFFFF
        raise CompilerError(f"Expression is not an fp4x4 constant: {node}")

    def eval_import_cond_expr(self, node: Any) -> int:
        """Evaluate an `import[...]` condition, treating undefined identifiers as 0."""
        if isinstance(node, IntLit):
            return node.val & 0xFFFF
        if isinstance(node, VarRef):
            return self.constants.get(node.name, 0) & 0xFFFF
        if isinstance(node, UnaryOp):
            v = self.eval_import_cond_expr(node.operand)
            if node.op == "!": return 1 if v == 0 else 0
            if node.op == "~": return (~v) & 0xFFFF
            if node.op == "-": return (-v) & 0xFFFF
            if node.op == "+": return v
        if isinstance(node, BinaryOp):
            l = self.eval_import_cond_expr(node.lhs)
            r = self.eval_import_cond_expr(node.rhs)
            if node.op == "&&": return 1 if (l != 0 and r != 0) else 0
            if node.op == "||": return 1 if (l != 0 or r != 0) else 0
            if node.op == "==": return 1 if l == r else 0
            if node.op == "!=": return 1 if l != r else 0
            if node.op == "<":  return 1 if l < r else 0
            if node.op == "<=": return 1 if l <= r else 0
            if node.op == ">":  return 1 if l > r else 0
            if node.op == ">=": return 1 if l >= r else 0
            if node.op == "|":  return (l | r) & 0xFFFF
            if node.op == "&":  return (l & r) & 0xFFFF
            if node.op == "^":  return (l ^ r) & 0xFFFF
        return self.eval_const(node) & 0xFFFF

    def eval_const(self, node: Any) -> int:
        if isinstance(node, IntLit):
            return node.val
        if isinstance(node, FloatLit):
            return node.bits
        if isinstance(node, Fp4Lit):
            return node.bits
        if isinstance(node, ChanCtorExpr):
            core_val = self.eval_const(node.core_expr) & 0x00FF
            return (core_val | 0x8000) if node.is_mbox else core_val
        if isinstance(node, VarRef) and node.name in self.constants:
            return self.constants[node.name]
        if isinstance(node, UnaryOp):
            if node.op == "-" and (isinstance(node.operand, FloatLit) or (isinstance(node.operand, VarRef) and node.operand.name in self.f16_constants)):
                return (self.eval_const(node.operand) ^ 0x8000) & 0xFFFF
            val = self.eval_const(node.operand)
            if node.op == '-': return (-val) & 0xFFFF
            if node.op == '~': return (~val) & 0xFFFF
            if node.op == '!': return 1 if val == 0 else 0
        if isinstance(node, BinaryOp):
            l = self.eval_const(node.lhs)
            r = self.eval_const(node.rhs)
            if node.op == '+': return (l + r) & 0xFFFF
            if node.op == '-': return (l - r) & 0xFFFF
            if node.op == '*': return (l * r) & 0xFFFF
            if node.op == '/': return (l // r) & 0xFFFF if r != 0 else 0xFFFF
            if node.op == '%': return (l % r) & 0xFFFF if r != 0 else 0
            if node.op == '&': return (l & r) & 0xFFFF
            if node.op == '|': return (l | r) & 0xFFFF
            if node.op == '^': return (l ^ r) & 0xFFFF
            if node.op == '&&': return 1 if l != 0 and r != 0 else 0
            if node.op == '||': return 1 if l != 0 or r != 0 else 0
            if node.op == '<<': return (l << r) & 0xFFFF
            if node.op == '>>': return (l >> r) & 0xFFFF
        raise CompilerError(f"Expression is not a constant: {node}")

# ==============================================================================
# Optimizing Backend: Basic-Block Register/Memory Value Tracker & Peephole Pass
# ==============================================================================

class AssemblyOptimizer:
    """
    Sound intra-function assembly optimizer for ACT4 -> MicroRISC4 codegen:
      1. Dead code elimination after unconditional jumps/returns.
      2. Jump-to-next-label elimination, jump-to-jump/ret threading, and
         dead compiler-internal label pruning.
      3. APUSH_R1 / APOP_R1|R2 -> R3 register spill promotion (CFG-liveness verified).
      4. Basic-block value numbering (register constant/address/copy tracking +
         safe non-MMIO/non-ISR scalar memory-slot caching).
      5. Exact CFG backward liveness + MicroRISC4 peepholes:
         - dead register write elimination,
         - small-immediate (2..15) LOAD16 -> LD R0, k; <ALU|LD> compaction,
         - +/-1 and +/-2 constant ADD/SUB -> INC/DEC compaction,
         - copy-chain and indirect-address collapse (LD Ra, Rb; LD Rc, (Ra) -> LD Rc, (Rb)).
    Inline `asm { ... }` blocks are preserved verbatim and treated as full barriers.
    """

    REGS = ("R0", "R1", "R2", "R3")
    ALL_REGS = frozenset(REGS)
    INLINE_BEGIN = ";__ACT4_INLINE_ASM_BEGIN__"
    INLINE_END = ";__ACT4_INLINE_ASM_END__"

    # Compiler-internal label prefixes safe for jump threading / dead-label pruning
    INTERNAL_LABEL_PREFIXES = (
        "_else_", "_endif_", "_while_start_", "_while_exit_",
        "_eq_skip_", "_skip_", "_or_true_", "_and_false_",
        "_not_true_", "_not_done_", "_log_false_", "_log_done_",
        "_eq_true_", "_eq_done_", "_ne_false_", "_ne_done_",
        "_select_poll_", "_select_done_", "_select_next_",
        "_shl_loop_", "_shl_done_", "_shr_loop_", "_shr_done_",
        "_shla_loop_", "_shla_done_", "_shra_loop_", "_shra_done_",
    )

    # Known runtime helpers: (reads, kills, pure_mem)
    # Note: RCALL expands to LOAD16 R0, target; LINK R0, R0 so R0 is always killed first.
    HELPER_SPECS: Dict[str, Tuple[frozenset, frozenset, bool]] = {
        "_ACT4_APUSH_R1": (frozenset({"R1"}), frozenset({"R0"}), True),
        "_ACT4_APOP_R1":  (frozenset(), frozenset({"R0", "R1"}), True),
        "_ACT4_APOP_R2":  (frozenset(), frozenset({"R0", "R2"}), True),
        "_ACT4_GETBYTE":  (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_SETBYTE":  (frozenset({"R1", "R2", "R3"}), frozenset({"R0", "R1", "R2", "R3"}), False),
        "_CMP_LT":        (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_CMP_LE":        (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_CMP_GT":        (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_CMP_GE":        (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_HW_MUL":   (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_HW_DIV":   (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_HW_MOD":   (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_HW_SHL":   (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_HW_SHR":   (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_ADD":  (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_SUB":  (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_MUL":  (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_DIV":  (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_CMP":  (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_MIN":  (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_MAX":  (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_SQRT": (frozenset({"R1"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_ITOF": (frozenset({"R1"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_UTOF": (frozenset({"R1"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_FTOI": (frozenset({"R1"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_FTOU": (frozenset({"R1"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_ABS":  (frozenset({"R1"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_FPU_NEG":  (frozenset({"R1"}), frozenset({"R0", "R1", "R2", "R3"}), True),
        "_ACT4_CSP_SEND":     (frozenset({"R1", "R2"}), frozenset({"R0", "R1", "R2", "R3"}), False),
        "_ACT4_CSP_RECV":     (frozenset({"R1"}), frozenset({"R0", "R1", "R2", "R3"}), False),
        "_ACT4_CSP_TRY_RECV": (frozenset({"R1"}), frozenset({"R0", "R1", "R2", "R3"}), False),
        "_ACT4_CSP_SPAWN":    (frozenset({"R1"}), frozenset({"R0", "R1", "R2", "R3"}), False),
        "MULT":           (frozenset(), frozenset({"R0", "R1", "R2"}), True),
        "DIV":            (frozenset(), frozenset({"R0", "R1", "R2", "R3"}), True),
        "MOD":            (frozenset(), frozenset({"R0", "R1", "R2", "R3"}), True),
    }

    _RE_LOAD16 = re.compile(r"^LOAD16\s+(R[0-3]),\s*(\S+)$")
    _RE_LD0 = re.compile(r"^LD0\s+(R[0-3])$")
    _RE_LD_IMM = re.compile(r"^LD\s+(R0),\s*(\d+)$")
    _RE_LD_REG = re.compile(r"^LD\s+(R[0-3]),\s*(R[0-3])$")
    _RE_LD_LOAD = re.compile(r"^LD\s+(R[0-3]),\s*\((R[0-3])\)$")
    _RE_LD_STORE = re.compile(r"^LD\s+\((R[0-3])\),\s*(R[0-3])$")
    _RE_ALU = re.compile(r"^(ADD|SUB|AND|OR|XOR)\s+(R[0-3]),\s*(R[0-3])$")
    _RE_UNARY = re.compile(r"^(INC|DEC|SHIFT\.L|SHIFT\.R|SHIFT\.AR|ROT\.L|ROT\.R|NOT)\s+(R[0-3])$")
    _RE_JMP = re.compile(r"^JMP\s+(R[0-3])$")
    _RE_JCOND = re.compile(r"^(JMP\.Z|JMP\.M)\s+(R[0-3]),\s*(R[0-3])$")
    _RE_RCALL = re.compile(r"^RCALL\s+(\S+)$")
    _RE_LINK = re.compile(r"^LINK\s+(R[0-3]),\s*(R[0-3])$")
    _RE_STACK = re.compile(r"^(RPUSH|RPOP|APUSH|APOP)\s+(R[0-3])$")
    _RE_TRAP = re.compile(r"^TRAP\s+(R[0-3]),\s*(\S+)$")

    def __init__(self, safe_cache_syms: set, fn_name: str, is_trap_fn: bool = False, is_void_fn: bool = False):
        self.safe_cache_syms = safe_cache_syms
        self.fn_name = fn_name
        self.is_trap_fn = is_trap_fn
        self.is_void_fn = is_void_fn
        self.iret_label = f"_{fn_name}_iret"

    @classmethod
    def _parse_int(cls, tok: str) -> Optional[int]:
        if tok.startswith(("0x", "0X")):
            try:
                return int(tok, 16) & 0xFFFF
            except ValueError:
                return None
        if tok.isdigit():
            return int(tok, 10) & 0xFFFF
        return None

    @classmethod
    def _is_internal_label(cls, lbl: str) -> bool:
        return lbl.startswith(cls.INTERNAL_LABEL_PREFIXES)

    @classmethod
    def _parse_line(cls, line: str, in_inline: bool) -> Tuple[str, Any]:
        s = line.strip()
        if s == cls.INLINE_BEGIN:
            return ("INLINE_BEGIN", line)
        if s == cls.INLINE_END:
            return ("INLINE_END", line)
        if in_inline:
            return ("INLINE", line)
        if not s or s.startswith(";"):
            return ("TRIVIA", line)
        if s.endswith(":") and " " not in s and "\t" not in s:
            return ("LABEL", s[:-1])
        m = cls._RE_LOAD16.match(s)
        if m:
            return ("LOAD16", (m.group(1), m.group(2)))
        m = cls._RE_LD0.match(s)
        if m:
            return ("LD0", m.group(1))
        m = cls._RE_LD_IMM.match(s)
        if m:
            return ("LD_IMM", (m.group(1), int(m.group(2), 10)))
        m = cls._RE_LD_REG.match(s)
        if m:
            return ("LD_REG", (m.group(1), m.group(2)))
        m = cls._RE_LD_LOAD.match(s)
        if m:
            return ("LD_LOAD", (m.group(1), m.group(2)))
        m = cls._RE_LD_STORE.match(s)
        if m:
            return ("LD_STORE", (m.group(1), m.group(2)))
        m = cls._RE_ALU.match(s)
        if m:
            return ("ALU", (m.group(1), m.group(2), m.group(3)))
        m = cls._RE_UNARY.match(s)
        if m:
            return ("UNARY", (m.group(1), m.group(2)))
        m = cls._RE_JMP.match(s)
        if m:
            return ("JMP", m.group(1))
        m = cls._RE_JCOND.match(s)
        if m:
            return ("JCOND", (m.group(1), m.group(2), m.group(3)))
        m = cls._RE_RCALL.match(s)
        if m:
            return ("RCALL", m.group(1))
        m = cls._RE_LINK.match(s)
        if m:
            return ("LINK", (m.group(1), m.group(2)))
        m = cls._RE_STACK.match(s)
        if m:
            return ("STACK", (m.group(1), m.group(2)))
        m = cls._RE_TRAP.match(s)
        if m:
            return ("TRAP", (m.group(1), m.group(2)))
        if s in ("RRET", "ERET"):
            return ("RET", s)
        return ("OTHER", line)

    @classmethod
    def _tokenize_lines(cls, lines: List[str]) -> List[Tuple[str, Any, str]]:
        out: List[Tuple[str, Any, str]] = []
        in_inline = False
        for line in lines:
            kind, data = cls._parse_line(line, in_inline)
            if kind == "INLINE_BEGIN":
                in_inline = True
                out.append((kind, data, line))
            elif kind == "INLINE_END":
                in_inline = False
                out.append((kind, data, line))
            else:
                out.append((kind, data, line))
        return out

    @staticmethod
    def _fmt(text: str) -> str:
        return f"    {text}"

    def _pass_dead_after_jmp(self, lines: List[str]) -> List[str]:
        toks = self._tokenize_lines(lines)
        out: List[str] = []
        unreachable = False
        for kind, data, raw in toks:
            if kind == "INLINE_BEGIN":
                unreachable = False
                out.append(raw)
                continue
            if kind == "INLINE_END":
                out.append(raw)
                continue
            if kind == "INLINE":
                out.append(raw)
                continue
            if kind == "LABEL":
                unreachable = False
                out.append(raw)
                continue
            if kind == "TRIVIA":
                if not unreachable:
                    out.append(raw)
                continue
            if unreachable:
                continue
            out.append(raw)
            if kind in ("JMP", "RET"):
                unreachable = True
        return out

    def _pass_jump_opt(self, lines: List[str]) -> List[str]:
        toks = self._tokenize_lines(lines)
        n = len(toks)

        # Collect symbols mentioned inside inline asm blocks so we never prune/retarget them
        inline_text = "\n".join(raw for kind, _, raw in toks if kind == "INLINE")

        # 1. Build trivial jump-target map: internal label L -> target T
        #    if L's first real instruction is LOAD16 R0, T; JMP R0 (passing through stacked labels)
        direct_target: Dict[str, str] = {}
        i = 0
        while i < n:
            if toks[i][0] == "LABEL":
                lbl = toks[i][1]
                # Find first non-TRIVIA, non-LABEL item
                j = i + 1
                while j < n and toks[j][0] in ("TRIVIA", "LABEL"):
                    j += 1
                # Find next non-TRIVIA item after j
                k = j + 1
                while k < n and toks[k][0] == "TRIVIA":
                    k += 1
                if (
                    self._is_internal_label(lbl)
                    and lbl not in inline_text
                    and j < n and k < n
                    and toks[j][0] == "LOAD16" and toks[j][1][0] == "R0"
                    and toks[k][0] == "JMP" and toks[k][1] == "R0"
                ):
                    tgt = toks[j][1][1]
                    if tgt != lbl and self._parse_int(tgt) is None:
                        direct_target[lbl] = tgt
            i += 1

        def resolve_chain(lbl: str) -> str:
            seen = set()
            cur = lbl
            while cur in direct_target and cur not in seen:
                seen.add(cur)
                cur = direct_target[cur]
            return cur

        # Rewrite LOAD16 Rr, L followed by JMP Rr or JCOND Rr, Ry -> resolved target
        rewritten: List[str] = []
        i = 0
        while i < n:
            kind, data, raw = toks[i]
            if kind == "LOAD16":
                reg, opnd = data
                if opnd in direct_target:
                    # Look ahead to next real instruction
                    j = i + 1
                    while j < n and toks[j][0] == "TRIVIA":
                        j += 1
                    if j < n:
                        nk, nd, _ = toks[j]
                        if (nk == "JMP" and nd == reg) or (nk == "JCOND" and nd[1] == reg):
                            new_tgt = resolve_chain(opnd)
                            if new_tgt != opnd:
                                rewritten.append(self._fmt(f"LOAD16  {reg}, {new_tgt}"))
                                i += 1
                                continue
            rewritten.append(raw)
            i += 1

        # 2. Eliminate LOAD16 R0, L; JMP R0 when L: immediately follows (skipping trivia & other labels)
        toks = self._tokenize_lines(rewritten)
        n = len(toks)
        after_fallthrough: List[str] = []
        i = 0
        while i < n:
            kind, data, raw = toks[i]
            if kind == "LOAD16" and data[0] == "R0":
                j = i + 1
                while j < n and toks[j][0] == "TRIVIA":
                    j += 1
                if j < n and toks[j][0] == "JMP" and toks[j][1] == "R0":
                    tgt = data[1]
                    # Check if tgt is one of the immediately following labels
                    k = j + 1
                    found_next = False
                    while k < n and toks[k][0] in ("TRIVIA", "LABEL"):
                        if toks[k][0] == "LABEL" and toks[k][1] == tgt:
                            found_next = True
                            break
                        k += 1
                    if found_next:
                        i = j + 1
                        continue
            after_fallthrough.append(raw)
            i += 1

        # 3. Prune unreferenced compiler-internal labels so adjacent blocks merge
        toks = self._tokenize_lines(after_fallthrough)
        referenced = set()
        for kind, data, raw in toks:
            if kind == "LOAD16":
                referenced.add(data[1])
            elif kind == "RCALL":
                referenced.add(data)
            elif kind in ("INLINE", "OTHER"):
                for m in re.finditer(r"[A-Za-z_][A-Za-z0-9_]*", raw):
                    referenced.add(m.group(0))

        final_lines: List[str] = []
        for kind, data, raw in toks:
            if kind == "LABEL" and self._is_internal_label(data) and data not in referenced:
                continue
            final_lines.append(raw)
        return final_lines

    def _compute_liveness(self, toks: List[Tuple[str, Any, str]]) -> List[frozenset]:
        """Exact iterative backward register liveness over the function's CFG."""
        n = len(toks)
        label_idx: Dict[str, int] = {}
        for idx, (kind, data, _) in enumerate(toks):
            if kind == "LABEL":
                label_idx[data] = idx

        # Precompute branch target label (if immediately preceded by LOAD16 tgt_reg, label)
        branch_target: Dict[int, Optional[str]] = {}
        for idx, (kind, data, _) in enumerate(toks):
            if kind in ("JMP", "JCOND"):
                treg = data if kind == "JMP" else data[1]
                # Scan backward within same BB for LOAD16 treg, lbl
                found = None
                p = idx - 1
                while p >= 0:
                    pk, pd, _ = toks[p]
                    if pk == "TRIVIA":
                        p -= 1
                        continue
                    if pk == "LOAD16" and pd[0] == treg:
                        found = pd[1]
                        break
                    # Stop if treg might be modified or BB boundary crossed
                    if pk in ("LABEL", "JMP", "JCOND", "RCALL", "LINK", "TRAP", "RET", "INLINE", "INLINE_BEGIN", "INLINE_END", "OTHER"):
                        break
                    if pk == "LD0" and pd == treg:
                        break
                    if pk in ("LD_IMM", "LD_REG", "LD_LOAD") and pd[0] == treg:
                        break
                    if pk == "ALU" and pd[1] == treg:
                        break
                    if pk == "UNARY" and pd[1] == treg:
                        break
                    if pk == "STACK" and pd[0] in ("RPOP", "APOP") and pd[1] == treg:
                        break
                    p -= 1
                branch_target[idx] = found

        # Precompute (use, def, succs, ext_live) for each index
        uses: List[frozenset] = []
        defs: List[frozenset] = []
        succs: List[List[int]] = []
        ext_live: List[frozenset] = []

        for idx, (kind, data, _) in enumerate(toks):
            nxt = [idx + 1] if idx + 1 < n else []
            el = frozenset()
            if kind in ("TRIVIA", "LABEL"):
                u, d = frozenset(), frozenset()
            elif kind == "LOAD16":
                u, d = frozenset(), frozenset({data[0]})
            elif kind == "LD0":
                u, d = frozenset(), frozenset({data})
            elif kind == "LD_IMM":
                u, d = frozenset(), frozenset({data[0]})
            elif kind == "LD_REG":
                u, d = frozenset({data[1]}), frozenset({data[0]})
            elif kind == "LD_LOAD":
                u, d = frozenset({data[1]}), frozenset({data[0]})
            elif kind == "LD_STORE":
                u, d = frozenset({data[0], data[1]}), frozenset()
            elif kind == "ALU":
                u, d = frozenset({data[1], data[2]}), frozenset({data[1]})
            elif kind == "UNARY":
                u, d = frozenset({data[1]}), frozenset({data[1]})
            elif kind == "STACK":
                op, reg = data
                if op in ("RPUSH", "APUSH"):
                    u, d = frozenset({reg}), frozenset()
                else:
                    u, d = frozenset(), frozenset({reg})
            elif kind == "JMP":
                u, d = frozenset({data}), frozenset()
                tgt = branch_target.get(idx)
                if tgt == "_ACT4_RET":
                    nxt = []
                    el = frozenset() if self.is_void_fn else frozenset({"R1"})
                elif tgt == self.iret_label and tgt in label_idx:
                    nxt = [label_idx[tgt]]
                elif tgt is not None and tgt in label_idx:
                    nxt = [label_idx[tgt]]
                else:
                    nxt = []
                    el = self.ALL_REGS
            elif kind == "JCOND":
                _, treg, test_reg = data
                u, d = frozenset({treg, test_reg}), frozenset()
                tgt = branch_target.get(idx)
                if tgt == "_ACT4_RET":
                    el = frozenset() if self.is_void_fn else frozenset({"R1"})
                elif tgt is not None and tgt in label_idx:
                    nxt = nxt + [label_idx[tgt]]
                else:
                    el = self.ALL_REGS
            elif kind == "RCALL":
                spec = self.HELPER_SPECS.get(data)
                if spec is not None:
                    u, d, _ = spec
                else:
                    # Unknown ACT4 user function: RCALL writes R0 first; conservatively read R1-R3
                    u = frozenset({"R1", "R2", "R3"})
                    d = frozenset({"R0"})
            elif kind == "LINK":
                # Indirect call via function pointer in data[0]; may read args or R1-R3
                u = self.ALL_REGS
                d = frozenset({"R0"})
            elif kind == "RET":
                u = frozenset() if self.is_trap_fn else frozenset({"R1"})
                d = frozenset()
                nxt = []
            elif kind in ("TRAP", "INLINE", "INLINE_BEGIN", "INLINE_END", "OTHER"):
                u = self.ALL_REGS
                d = frozenset()
            else:
                u = self.ALL_REGS
                d = frozenset()
            uses.append(u)
            defs.append(d)
            succs.append(nxt)
            ext_live.append(el)

        live_in: List[frozenset] = [frozenset()] * n
        live_out: List[frozenset] = [frozenset()] * n
        changed = True
        while changed:
            changed = False
            for idx in range(n - 1, -1, -1):
                out_set = ext_live[idx]
                for s in succs[idx]:
                    out_set = out_set | live_in[s]
                in_set = uses[idx] | (out_set - defs[idx])
                if out_set != live_out[idx] or in_set != live_in[idx]:
                    live_out[idx] = out_set
                    live_in[idx] = in_set
                    changed = True
        return live_out

    def _pass_promote_apush_r3(self, lines: List[str]) -> List[str]:
        """Promote straight-line RCALL _ACT4_APUSH_R1 ... RCALL _ACT4_APOP_R1|R2 to R3."""
        toks = self._tokenize_lines(lines)
        live_out = self._compute_liveness(toks)
        n = len(toks)
        out = list(lines)

        def touches_r3(kind: str, data: Any) -> bool:
            if kind in ("TRIVIA",):
                return False
            if kind in ("LOAD16", "LD_IMM"):
                return data[0] == "R3"
            if kind == "LD0":
                return data == "R3"
            if kind in ("LD_REG", "LD_LOAD", "LD_STORE"):
                return data[0] == "R3" or data[1] == "R3"
            if kind == "ALU":
                return data[1] == "R3" or data[2] == "R3"
            if kind == "UNARY":
                return data[1] == "R3"
            return True

        i = 0
        while i < n:
            if toks[i][0] == "RCALL" and toks[i][1] == "_ACT4_APUSH_R1":
                j = i + 1
                ok = True
                pop_target = None
                while j < n:
                    jk, jd, _ = toks[j]
                    if jk == "RCALL" and jd in ("_ACT4_APOP_R1", "_ACT4_APOP_R2"):
                        pop_target = "R1" if jd == "_ACT4_APOP_R1" else "R2"
                        break
                    if jk == "TRIVIA":
                        j += 1
                        continue
                    if jk in ("LABEL", "JMP", "JCOND", "RCALL", "LINK", "TRAP", "RET",
                              "STACK", "INLINE", "INLINE_BEGIN", "INLINE_END", "OTHER"):
                        ok = False
                        break
                    if touches_r3(jk, jd):
                        ok = False
                        break
                    j += 1
                if ok and pop_target is not None and "R3" not in live_out[j]:
                    out[i] = self._fmt("LD      R3, R1")
                    out[j] = self._fmt(f"LD      {pop_target}, R3")
                    i = j + 1
                    continue
            i += 1
        return out

    def _pass_value_numbering(self, lines: List[str]) -> List[str]:
        """Basic-block register value tracking & safe memory-slot caching."""
        toks = self._tokenize_lines(lines)
        out: List[str] = []

        next_vn = 1
        const_to_vn: Dict[int, int] = {}
        vn_to_const: Dict[int, int] = {}
        addr_to_vn: Dict[str, int] = {}
        vn_to_addr: Dict[int, str] = {}
        reg_vn: Dict[str, Optional[int]] = {r: None for r in self.REGS}
        mem_vn: Dict[str, int] = {}

        def new_vn() -> int:
            nonlocal next_vn
            v = next_vn
            next_vn += 1
            return v

        def get_const_vn(val: int) -> int:
            val &= 0xFFFF
            v = const_to_vn.get(val)
            if v is None:
                v = new_vn()
                const_to_vn[val] = v
                vn_to_const[v] = val
            return v

        def get_addr_vn(sym: str) -> int:
            v = addr_to_vn.get(sym)
            if v is None:
                v = new_vn()
                addr_to_vn[sym] = v
                vn_to_addr[v] = sym
            return v

        def find_reg_with(vn: int, exclude: str = "") -> Optional[str]:
            for r in self.REGS:
                if r != exclude and reg_vn[r] == vn:
                    return r
            return None

        def reset_all():
            for r in self.REGS:
                reg_vn[r] = None
            mem_vn.clear()

        def reset_regs(regs):
            for r in regs:
                reg_vn[r] = None

        for kind, data, raw in toks:
            if kind == "TRIVIA":
                out.append(raw)
                continue
            if kind in ("INLINE_BEGIN", "INLINE_END", "INLINE"):
                reset_all()
                out.append(raw)
                continue
            if kind in ("LABEL", "JMP", "RET", "TRAP", "LINK", "OTHER"):
                reset_all()
                out.append(raw)
                continue
            if kind == "JCOND":
                # Fall-through path retains exact register & memory state
                out.append(raw)
                continue
            if kind == "STACK":
                op, reg = data
                out.append(raw)
                if op in ("RPOP", "APOP"):
                    reg_vn[reg] = new_vn()
                continue
            if kind == "RCALL":
                out.append(raw)
                spec = self.HELPER_SPECS.get(data)
                if spec is not None:
                    _, kills, pure_mem = spec
                    reset_regs(kills)
                    if not pure_mem:
                        mem_vn.clear()
                else:
                    reset_all()
                continue

            if kind == "LD0":
                reg = data
                vn = get_const_vn(0)
                if reg_vn[reg] == vn:
                    continue
                out.append(raw)
                reg_vn[reg] = vn
                continue

            if kind == "LD_IMM":
                reg, val = data
                vn = get_const_vn(val)
                if reg_vn[reg] == vn:
                    continue
                out.append(raw)
                reg_vn[reg] = vn
                continue

            if kind == "LOAD16":
                reg, opnd = data
                ival = self._parse_int(opnd)
                if ival is not None:
                    vn = get_const_vn(ival)
                    if reg_vn[reg] == vn:
                        continue
                    other = find_reg_with(vn, exclude=reg)
                    if other is not None:
                        out.append(self._fmt(f"LD      {reg}, {other}"))
                        reg_vn[reg] = vn
                        continue
                    cur_c = vn_to_const.get(reg_vn[reg]) if reg_vn[reg] is not None else None
                    if ival == 0:
                        out.append(self._fmt(f"LD0     {reg}"))
                    elif reg == "R0" and 0 <= ival <= 15:
                        out.append(self._fmt(f"LD      R0, {ival}"))
                    elif cur_c is not None and ((cur_c + 1) & 0xFFFF) == ival:
                        out.append(self._fmt(f"INC     {reg}"))
                    elif cur_c is not None and ((cur_c - 1) & 0xFFFF) == ival:
                        out.append(self._fmt(f"DEC     {reg}"))
                    else:
                        out.append(raw)
                    reg_vn[reg] = vn
                else:
                    vn = get_addr_vn(opnd)
                    if reg_vn[reg] == vn:
                        continue
                    other = find_reg_with(vn, exclude=reg)
                    if other is not None:
                        out.append(self._fmt(f"LD      {reg}, {other}"))
                    else:
                        out.append(raw)
                    reg_vn[reg] = vn
                continue

            if kind == "LD_REG":
                dst, src = data
                if dst == src:
                    continue
                if reg_vn[src] is not None and reg_vn[dst] == reg_vn[src]:
                    continue
                out.append(raw)
                if reg_vn[src] is None:
                    reg_vn[src] = new_vn()
                reg_vn[dst] = reg_vn[src]
                continue

            if kind == "LD_LOAD":
                dst, areg = data
                sym = vn_to_addr.get(reg_vn[areg]) if reg_vn[areg] is not None else None
                if sym is not None and sym in self.safe_cache_syms:
                    cached = mem_vn.get(sym)
                    if cached is not None:
                        if reg_vn[dst] == cached:
                            continue
                        other = find_reg_with(cached, exclude=dst)
                        if other is not None:
                            out.append(self._fmt(f"LD      {dst}, {other}"))
                            reg_vn[dst] = cached
                            continue
                        cval = vn_to_const.get(cached)
                        if cval == 0:
                            out.append(self._fmt(f"LD0     {dst}"))
                            reg_vn[dst] = cached
                            continue
                        if dst == "R0" and cval is not None and 0 <= cval <= 15:
                            out.append(self._fmt(f"LD      R0, {cval}"))
                            reg_vn[dst] = cached
                            continue
                        out.append(raw)
                        reg_vn[dst] = cached
                        continue
                    # First load of safe scalar variable in this BB
                    out.append(raw)
                    vn = new_vn()
                    mem_vn[sym] = vn
                    reg_vn[dst] = vn
                    continue
                # Non-cached / pointer / MMIO load: never eliminate
                out.append(raw)
                reg_vn[dst] = new_vn()
                continue

            if kind == "LD_STORE":
                areg, src = data
                sym = vn_to_addr.get(reg_vn[areg]) if reg_vn[areg] is not None else None
                if sym is not None and sym in self.safe_cache_syms:
                    if reg_vn[src] is not None and mem_vn.get(sym) == reg_vn[src]:
                        continue
                    out.append(raw)
                    if reg_vn[src] is None:
                        reg_vn[src] = new_vn()
                    mem_vn[sym] = reg_vn[src]
                    continue
                # Arbitrary pointer / array / struct / MMIO store: invalidate all cached memory
                out.append(raw)
                mem_vn.clear()
                continue

            if kind == "UNARY":
                op, reg = data
                cur_c = vn_to_const.get(reg_vn[reg]) if reg_vn[reg] is not None else None
                out.append(raw)
                if cur_c is not None:
                    if op == "INC":
                        reg_vn[reg] = get_const_vn((cur_c + 1) & 0xFFFF)
                    elif op == "DEC":
                        reg_vn[reg] = get_const_vn((cur_c - 1) & 0xFFFF)
                    elif op == "SHIFT.L":
                        reg_vn[reg] = get_const_vn((cur_c << 1) & 0xFFFF)
                    elif op == "SHIFT.R":
                        reg_vn[reg] = get_const_vn((cur_c >> 1) & 0xFFFF)
                    elif op == "NOT":
                        reg_vn[reg] = get_const_vn((~cur_c) & 0xFFFF)
                    else:
                        reg_vn[reg] = new_vn()
                else:
                    reg_vn[reg] = new_vn()
                continue

            if kind == "ALU":
                op, dst, src = data
                if op == "XOR" and dst == src:
                    vn0 = get_const_vn(0)
                    if reg_vn[dst] == vn0:
                        continue
                    out.append(raw)
                    reg_vn[dst] = vn0
                    continue
                c_dst = vn_to_const.get(reg_vn[dst]) if reg_vn[dst] is not None else None
                c_src = vn_to_const.get(reg_vn[src]) if reg_vn[src] is not None else None
                if c_src == 0 and op in ("ADD", "SUB", "OR", "XOR"):
                    continue
                if c_src == 0 and op == "AND":
                    vn0 = get_const_vn(0)
                    if reg_vn[dst] != vn0:
                        out.append(self._fmt(f"LD0     {dst}"))
                        reg_vn[dst] = vn0
                    continue
                if c_dst is not None and c_src is not None:
                    if op == "ADD": res = (c_dst + c_src) & 0xFFFF
                    elif op == "SUB": res = (c_dst - c_src) & 0xFFFF
                    elif op == "AND": res = (c_dst & c_src) & 0xFFFF
                    elif op == "OR":  res = (c_dst | c_src) & 0xFFFF
                    else:             res = (c_dst ^ c_src) & 0xFFFF
                    vn_res = get_const_vn(res)
                    if reg_vn[dst] == vn_res:
                        continue
                    if res == 0:
                        out.append(self._fmt(f"LD0     {dst}"))
                    else:
                        out.append(raw)
                    reg_vn[dst] = vn_res
                    continue
                out.append(raw)
                reg_vn[dst] = new_vn()
                continue

            out.append(raw)
            reset_all()

        return out

    def _pass_peephole_liveness(self, lines: List[str]) -> List[str]:
        """Exact-CFG-liveness dead-write elimination, small-imm folding & copy collapse."""
        toks = self._tokenize_lines(lines)
        live_out = self._compute_liveness(toks)
        n = len(toks)
        out: List[str] = []

        def next_real(idx: int) -> Optional[int]:
            j = idx + 1
            while j < n and toks[j][0] == "TRIVIA":
                j += 1
            return j if j < n else None

        i = 0
        while i < n:
            kind, data, raw = toks[i]

            if kind in ("TRIVIA", "LABEL", "INLINE_BEGIN", "INLINE_END", "INLINE"):
                out.append(raw)
                i += 1
                continue

            # 1. Dead side-effect-free register writes
            if kind in ("LOAD16", "LD_IMM"):
                if data[0] not in live_out[i]:
                    i += 1
                    continue
            elif kind == "LD0":
                if data not in live_out[i]:
                    i += 1
                    continue
            elif kind == "LD_REG":
                if data[0] == data[1] or data[0] not in live_out[i]:
                    i += 1
                    continue
            elif kind == "ALU":
                if data[1] not in live_out[i]:
                    i += 1
                    continue
            elif kind == "UNARY":
                if data[1] not in live_out[i]:
                    i += 1
                    continue

            # 2. 3-insn pattern: LD0 R2; INC|DEC R2; ADD|SUB|AND|OR|XOR R1, R2
            if kind == "LD0" and data == "R2":
                j = next_real(i)
                k = next_real(j) if j is not None else None
                if (
                    j is not None and k is not None
                    and toks[j][0] == "UNARY" and toks[j][1][1] == "R2" and toks[j][1][0] in ("INC", "DEC")
                    and toks[k][0] == "ALU" and toks[k][1][1] == "R1" and toks[k][1][2] == "R2"
                    and "R2" not in live_out[k]
                ):
                    uop = toks[j][1][0]
                    aop = toks[k][1][0]
                    if (uop == "INC" and aop == "ADD") or (uop == "DEC" and aop == "SUB"):
                        out.append(self._fmt("INC     R1"))
                        i = k + 1
                        continue
                    if (uop == "INC" and aop == "SUB") or (uop == "DEC" and aop == "ADD"):
                        out.append(self._fmt("DEC     R1"))
                        i = k + 1
                        continue
                    if uop == "INC" and aop in ("AND", "OR", "XOR") and "R0" not in live_out[k]:
                        out.append(self._fmt("LD      R0, 1"))
                        out.append(self._fmt(f"{aop:<7s} R1, R0"))
                        i = k + 1
                        continue

            # 3. 2-insn pattern: LOAD16 Rr, 0x000k (2..15) + ALU R1, Rr  OR  standalone small LOAD16
            if kind == "LOAD16":
                reg, opnd = data
                ival = self._parse_int(opnd)
                if ival is not None and 2 <= ival <= 15 and reg != "R0":
                    j = next_real(i)
                    if (
                        j is not None
                        and toks[j][0] == "ALU"
                        and toks[j][1][2] == reg
                        and toks[j][1][1] != reg
                        and reg not in live_out[j]
                    ):
                        aop, dst_r, _ = toks[j][1]
                        if ival == 2 and aop == "ADD":
                            out.append(self._fmt(f"INC     {dst_r}"))
                            out.append(self._fmt(f"INC     {dst_r}"))
                            i = j + 1
                            continue
                        if ival == 2 and aop == "SUB":
                            out.append(self._fmt(f"DEC     {dst_r}"))
                            out.append(self._fmt(f"DEC     {dst_r}"))
                            i = j + 1
                            continue
                        if dst_r != "R0" and "R0" not in live_out[j]:
                            out.append(self._fmt(f"LD      R0, {ival}"))
                            out.append(self._fmt(f"{aop:<7s} {dst_r}, R0"))
                            i = j + 1
                            continue
                    # Standalone LOAD16 R1|R2|R3, 2..15 -> LD R0, k; LD Rr, R0 (2B vs 4-5B!)
                    if "R0" not in live_out[i]:
                        out.append(self._fmt(f"LD      R0, {ival}"))
                        out.append(self._fmt(f"LD      {reg}, R0"))
                        i += 1
                        continue

            # 4. Copy-chain & indirect-address collapse: LD Ra, Rb followed by use of dead Ra
            if kind == "LD_REG":
                ra, rb = data
                j = next_real(i)
                if j is not None:
                    nk, nd, _ = toks[j]
                    if nk == "LD_REG" and nd[1] == ra and (nd[0] == ra or ra not in live_out[j]):
                        rc = nd[0]
                        if rc != rb:
                            out.append(self._fmt(f"LD      {rc}, {rb}"))
                        i = j + 1
                        continue
                    if nk == "LD_LOAD" and nd[1] == ra and (nd[0] == ra or ra not in live_out[j]):
                        rc = nd[0]
                        out.append(self._fmt(f"LD      {rc}, ({rb})"))
                        i = j + 1
                        continue
                    if nk == "LD_STORE" and nd[0] == ra and ra not in live_out[j]:
                        rc = rb if nd[1] == ra else nd[1]
                        out.append(self._fmt(f"LD      ({rb}), {rc}"))
                        i = j + 1
                        continue
                    if nk == "LD_STORE" and nd[1] == ra and nd[0] != ra and ra not in live_out[j]:
                        out.append(self._fmt(f"LD      ({nd[0]}), {rb}"))
                        i = j + 1
                        continue
                    if nk == "ALU" and nd[2] == ra and nd[1] != ra and ra not in live_out[j]:
                        out.append(self._fmt(f"{nd[0]:<7s} {nd[1]}, {rb}"))
                        i = j + 1
                        continue

            out.append(raw)
            i += 1

        return out

    def optimize(self, fn_lines: List[str]) -> List[str]:
        cur = list(fn_lines)
        for _ in range(6):
            prev = cur
            cur = self._pass_dead_after_jmp(cur)
            cur = self._pass_jump_opt(cur)
            cur = self._pass_promote_apush_r3(cur)
            cur = self._pass_value_numbering(cur)
            cur = self._pass_peephole_liveness(cur)
            if cur == prev:
                break
        # Strip internal inline-asm sentinel markers before returning final assembly
        return [l for l in cur if l.strip() not in (self.INLINE_BEGIN, self.INLINE_END)]


# ==============================================================================
# Assembly Code Generator
# ==============================================================================

class CodeGen:
    def __init__(self, ast: List[ASTNode], structs: Dict[str, StructDef], constants: Dict[str, int],
                 string_literals: List[Tuple[str, str]], org: int = 0x0200, no_preamble: bool = False,
                 hw_math: bool = False, hw_fpu: bool = False, hw_fp4: bool = False,
                 hw_fp8: bool = False, hw_bf16: bool = False, optimize: bool = True,
                 f16_constants: Optional[set] = None, fp4_constants: Optional[set] = None,
                 fp4x4_constants: Optional[set] = None, include_dirs: Optional[List[str]] = None,
                 reloc_to: Optional[int] = None):
        self.ast = ast
        self.structs = structs
        self.constants = constants
        self.f16_constants: set = f16_constants if f16_constants is not None else set()
        self.fp4_constants: set = fp4_constants if fp4_constants is not None else set()
        self.fp4x4_constants: set = fp4x4_constants if fp4x4_constants is not None else set()
        self.string_literals = string_literals
        self.org = org
        self.no_preamble = no_preamble
        self.reloc_to = reloc_to
        self.hw_math = hw_math
        self.hw_fpu = hw_fpu
        self.hw_fp4 = hw_fp4
        self.hw_fp8 = hw_fp8
        self.hw_bf16 = hw_bf16
        self.optimize = optimize
        self.include_dirs: List[str] = list(include_dirs) if include_dirs else []
        self.asm: List[str] = []
        self.label_counter = 0
        self.func_metrics: List[Tuple[str, int, int]] = []
        self.size_stats: Dict[str, Any] = {}

        self.global_vars: Dict[str, VarDecl] = {}
        self.functions: Dict[str, FunctionDef] = {}
        self.current_func: Optional[FunctionDef] = None
        self.loop_stack: List[Tuple[str, str]] = []
        self.switch_depth: int = 0
        self.max_switch_depth: int = 0
        self.trap_bindings: Dict[int, str] = {}
        self.bss_entries: List[Tuple[str, int]] = []
        self.safe_cache_syms: set = set()
        self.uses_csp_send: bool = False
        self.uses_csp_recv: bool = False
        self.uses_csp_try_recv: bool = False
        self.uses_csp_spawn: bool = False
        self.uses_fpu_ops: set = set()
        self.uses_fp4_ops: set = set()
        self.uses_fp4_dot_acc: bool = False
        self.uses_fp4_pack4: bool = False
        self.uses_fp4_pack4_nibs: bool = False
        self.uses_fp4_splat: bool = False

    def new_label(self, prefix: str = "L") -> str:
        self.label_counter += 1
        return f"_{prefix}_{self.label_counter}"

    def emit(self, instruction: str):
        self.asm.append(f"    {instruction}")

    def emit_raw(self, line: str):
        self.asm.append(line)

    def generate(self) -> str:
        for node in self.ast:
            if isinstance(node, VarDecl):
                self.global_vars[node.name] = node
            elif isinstance(node, FunctionDef):
                self.functions[node.name] = node
                if node.trap_vector is not None:
                    if node.trap_vector in self.trap_bindings:
                        raise CompilerError(f"Trap vector {node.trap_vector} bound multiple times")
                    self.trap_bindings[node.trap_vector] = node.name

        self.emit_raw("; ==============================================================================")
        self.emit_raw("; Compiled by ACT4 MicroRISC4 Compiler (act4c)")
        self.emit_raw("; Target: MicroRISC4 16-bit Architecture")
        self.emit_raw("; ==============================================================================")
        self.emit_raw('.include "common.inc"')
        self.emit_raw("")

        for name, val in self.constants.items():
            self.emit_raw(f".define {name} 0x{val:04X}")
        self.emit_raw("")

        # Direct Stride Vector Table (0x0100 - 0x01FF)
        if not self.no_preamble:
            self.emit_raw("; ==============================================================================")
            self.emit_raw("; Hardware Direct Stride Vector Table (0x0100 - 0x01FF)")
            self.emit_raw("; Fixed 16-word (32-byte) stride per vector slot")
            self.emit_raw("; ==============================================================================")
            self.emit_raw(".org 0x0100")
            self.emit_raw("_reset_slot:")
            if self.reloc_to is not None:
                self.emit("LOAD16  R0, _act4_reloc_stub")
                self.emit("JMP     R0")
            else:
                self.emit("START_PROGRAM")

            if self.reloc_to is None or self.trap_bindings:
                for vec in range(1, 16):
                    slot_addr = 0x0100 + (vec * 16)
                    self.emit_raw(f"\n.org 0x{slot_addr:04X}")
                    self.emit_raw(f"_trap_{vec}_slot:")
                    if vec in self.trap_bindings:
                        fn_name = self.trap_bindings[vec]
                        self.emit("RPUSH   R0")
                        self.emit(f"LOAD16  R0, _{fn_name}")
                        self.emit("JMP     R0")
                    elif vec == 14:
                        # Hardware async cross-trap latches PC into EPC without touching R0
                        self.emit("ERET")
                    else:
                        self.emit("JMP     R0")
            self.emit_raw("")

        # Application Code & Global Data (0x0200 or user --org)
        self.emit_raw("; ==============================================================================")
        if self.reloc_to is not None:
            stub_org = 0x0110 if (not self.no_preamble and not self.trap_bindings and self.org == 0x0200) else self.org
            self.emit_raw(f"; Self-Relocating Stub (Load 0x{stub_org:04X} -> Run 0x{self.reloc_to:04X})")
            self.emit_raw("; ==============================================================================")
            self.emit_raw(f".org 0x{stub_org:04X}")
            self.emit_raw("_act4_reloc_stub:")
            self.emit("LOAD16  R1, _act4_reloc_src")
            self.emit(f"LOAD16  R2, 0x{self.reloc_to:04X}")
            self.emit("LOAD16  R3, _act4_bss_start")
            self.emit("SUB     R3, R2")
            self.emit_raw("_act4_reloc_loop:")
            self.emit("LOAD16  R0, _act4_reloc_done")
            self.emit("JMP.Z   R0, R3")
            self.emit("LD      R0, (R1++)")
            self.emit("LD      (R2), R0")
            self.emit("INC     R2")
            self.emit("DEC     R3")
            self.emit("LOAD16  R0, _act4_reloc_loop")
            self.emit("JMP     R0")
            self.emit_raw("_act4_reloc_done:")
            self.emit("LOAD16  R0, _act4_reloc_entry")
            self.emit("JMP     R0")
            self.emit(".align")
            self.emit_raw("_act4_reloc_src:")
            self.emit_raw(f".phase 0x{self.reloc_to:04X}")
            self.emit_raw("_act4_reloc_entry:")
            self.emit("LOAD16  R0, _act4_reloc_cold")
            self.emit("JMP     R0")
            self.emit(".align")
            self.emit_raw("_act4_reloc_magic:")
            self.emit(".word   0x424F")
            self.emit(".word   0x4F54")
            self.emit_raw("_act4_reloc_cold:")
            self.emit("START_PROGRAM")
            self.emit_raw("")
        else:
            self.emit_raw(f"; Application Code & Global Storage (Origin 0x{self.org:04X})")
            self.emit_raw("; ==============================================================================")
            self.emit_raw(f".org 0x{self.org:04X}")
            self.emit_raw("")

        if self.no_preamble and "main" in self.functions:
            # Place a 3-word entry trampoline at --org so external loaders
            # (e.g. worker_stub.asm LINK to APP_LOAD_ADDR) enter _main while
            # preserving caller return address in R0.
            self.emit_raw("_entry:")
            self.emit("LOAD16  R1, _main")
            self.emit("JMP     R1")
            self.emit_raw("")

        # Dead-function elimination: when `main` exists, only emit functions
        # reachable from `main`, bound `@ trap(N)` ISRs, or global initializers.
        reachable = self.compute_reachable_functions()
        self.safe_cache_syms = self.compute_safe_cache_syms()

        # Generate Functions (recording per-function size metrics for --size-report)
        emitted_funcs = 0
        pruned_funcs = 0
        for node in self.ast:
            if isinstance(node, FunctionDef):
                if reachable is None or node.name in reachable:
                    asm_s = len(self.asm)
                    bss_s = len(self.bss_entries)
                    self.gen_function(node)
                    fn_code_w = self._estimate_asm_words(self.asm[asm_s:])
                    fn_bss_w = sum(sz for _, sz in self.bss_entries[bss_s:])
                    self.func_metrics.append((node.name, fn_code_w, fn_bss_w))
                    emitted_funcs += 1
                else:
                    pruned_funcs += 1

        # Self-contained runtime .bss zero-fill helper (called once at _main entry)
        if "main" in self.functions:
            self.emit_raw("; --- Runtime BSS Zero-Init Helper ---")
            self.emit_raw("_act4_zero_bss:")
            self.emit("RPUSH   R0")
            self.emit("LOAD16  R2, _act4_bss_start")
            self.emit("LOAD16  R3, _act4_bss_end")
            self.emit("SUB     R3, R2")
            self.emit("LOAD16  R0, _act4_zero_bss_done")
            self.emit("JMP.Z   R0, R3")
            self.emit("LD0     R1")
            self.emit_raw("_act4_zero_bss_loop:")
            self.emit("LD      (R2), R1")
            self.emit("INC     R2")
            self.emit("DEC     R3")
            self.emit("LOAD16  R0, _act4_zero_bss_done")
            self.emit("JMP.Z   R0, R3")
            self.emit("LOAD16  R0, _act4_zero_bss_loop")
            self.emit("JMP     R0")
            self.emit_raw("_act4_zero_bss_done:")
            self.emit("RRET")
            self.emit_raw("")

        # Optional Hardware Math Accelerator runtime helpers & CPU_CAPS guard (--hw-math)
        if self.hw_math:
            self.emit_raw("; --- Hardware Math Accelerator Runtime (--hw-math, MMIO 0x0010-0x0016) ---")
            if "main" in self.functions:
                self.emit_raw("_act4_require_hw_math:")
                self.emit("RPUSH   R0")
                self.emit("LOAD16  R0, 0x001C")       # CPU_CAPS
                self.emit("LD      R1, (R0)")
                self.emit("LD      R0, 8")            # CAP_MATH_ACCEL = 0x0008 (bit 3)
                self.emit("AND     R1, R0")
                self.emit("LOAD16  R0, _act4_hw_math_missing")
                self.emit("JMP.Z   R0, R1")
                self.emit("RRET")
                self.emit_raw("_act4_hw_math_missing:")
                use_sys_con = (
                    self.no_preamble
                    and "sys_puts" in self.functions
                    and (reachable is None or "sys_puts" in reachable)
                    and len(self.functions["sys_puts"].params) == 1
                )
                if use_sys_con:
                    fn_wc = self.functions["sys_puts"]
                    self.emit("LOAD16  R1, _act4_hw_math_err_msg")
                    self.emit(f"LOAD16  R0, _sys_puts_{fn_wc.params[0][0]}")
                    self.emit("LD      (R0), R1")
                    self.emit("RCALL   _sys_puts")
                else:
                    self.emit("LOAD16  R0, 0x001C")       # Check CAP_UART (bit 2) before direct UART print
                    self.emit("LD      R1, (R0)")
                    self.emit("LD      R0, 4")
                    self.emit("AND     R1, R0")
                    self.emit("LOAD16  R0, _act4_hw_math_exit")
                    self.emit("JMP.Z   R0, R1")
                    self.emit("LOAD16  R2, _act4_hw_math_err_msg")
                    self.emit_raw("_act4_hw_math_puts:")
                    self.emit("LD      R3, (R2++)")
                    self.emit("BYTE_GET_LO R1, R3")
                    self.emit("LOAD16  R0, _act4_hw_math_exit")
                    self.emit("JMP.Z   R0, R1")
                    self.emit("PUTC    R1")
                    self.emit("BYTE_GET_HI R1, R3")
                    self.emit("LOAD16  R0, _act4_hw_math_exit")
                    self.emit("JMP.Z   R0, R1")
                    self.emit("PUTC    R1")
                    self.emit("LOAD16  R0, _act4_hw_math_puts")
                    self.emit("JMP     R0")
                self.emit_raw("_act4_hw_math_exit:")
                if self.no_preamble:
                    # MR4OS worker app: pop guard return link and return R1=1 from _main -> SYS_EXIT(1)
                    self.emit("RPOP    R0")
                    self.emit("LD      R0, 1")
                    self.emit("LD      R1, R0")
                    self.emit("LOAD16  R0, _ACT4_RET")
                    self.emit("JMP     R0")
                else:
                    # Standalone binary: leave error code R1=1 and halt cleanly
                    self.emit("LD      R0, 1")
                    self.emit("LD      R1, R0")
                    self.emit_raw("_act4_hw_math_halt:")
                    self.emit("LOAD16  R0, _act4_hw_math_halt")
                    self.emit("JMP     R0")
                self.emit_raw("")

            # Register-direct 16-bit HW Math wrappers (R1=A, R2=B -> R1=result; zero APUSH/APOP!)
            self.emit_raw("_ACT4_HW_MUL:")
            self.emit("RPUSH   R0")
            self.emit("LD0     R3")                   # CMD_MUL = 0
            self.emit("LOAD16  R0, _ACT4_HW_EXEC")
            self.emit("JMP     R0")
            self.emit_raw("_ACT4_HW_DIV:")
            self.emit("RPUSH   R0")
            self.emit("LD      R0, 4")                # CMD_DIVU = 4
            self.emit("LD      R3, R0")
            self.emit("LOAD16  R0, _ACT4_HW_EXEC")
            self.emit("JMP     R0")
            self.emit_raw("_ACT4_HW_MOD:")
            self.emit("RPUSH   R0")
            self.emit("LD      R0, 5")                # CMD_REMU = 5
            self.emit("LD      R3, R0")
            self.emit("LOAD16  R0, _ACT4_HW_EXEC")
            self.emit("JMP     R0")
            self.emit_raw("_ACT4_HW_SHL:")
            self.emit("RPUSH   R0")
            self.emit("LOAD16  R0, 0xFFF0")
            self.emit("AND     R0, R2")
            self.emit("LOAD16  R3, _ACT4_HW_SHL_GO")
            self.emit("JMP.Z   R3, R0")
            self.emit("LD0     R1")
            self.emit("RRET")
            self.emit_raw("_ACT4_HW_SHL_GO:")
            self.emit("LD      R0, 8")                # CMD_SLL = 8
            self.emit("LD      R3, R0")
            self.emit("LOAD16  R0, _ACT4_HW_EXEC")
            self.emit("JMP     R0")
            self.emit_raw("_ACT4_HW_SHR:")
            self.emit("RPUSH   R0")
            self.emit("LOAD16  R0, 0xFFF0")
            self.emit("AND     R0, R2")
            self.emit("LOAD16  R3, _ACT4_HW_SHR_GO")
            self.emit("JMP.Z   R3, R0")
            self.emit("LD0     R1")
            self.emit("RRET")
            self.emit_raw("_ACT4_HW_SHR_GO:")
            self.emit("LD      R0, 9")                # CMD_SRL = 9
            self.emit("LD      R3, R0")
            self.emit_raw("_ACT4_HW_EXEC:")
            self.emit("LOAD16  R0, 0x0010")           # MATH_A_LO
            self.emit("LD      (R0), R1")
            self.emit("INC     R0")                   # 0x0011 MATH_A_HI = 0
            self.emit("LD0     R1")
            self.emit("LD      (R0), R1")
            self.emit("INC     R0")                   # 0x0012 MATH_B_LO
            self.emit("LD      (R0), R2")
            self.emit("INC     R0")                   # 0x0013 MATH_B_HI = 0
            self.emit("LD      (R0), R1")
            self.emit("INC     R0")                   # 0x0014 MATH_CMD = R3
            self.emit("LD      (R0), R3")
            self.emit("LD0     R2")
            self.emit("INC     R2")                   # R2 = 1 (busy bit mask; R0 remains 0x0014)
            self.emit_raw("_ACT4_HW_WAIT:")
            self.emit("LD      R1, (R0)")             # Poll MATH_CMD_STAT[0]
            self.emit("AND     R1, R2")
            self.emit("LOAD16  R3, _ACT4_HW_DONE")
            self.emit("JMP.Z   R3, R1")
            self.emit("LOAD16  R3, _ACT4_HW_WAIT")
            self.emit("JMP     R3")
            self.emit_raw("_ACT4_HW_DONE:")
            self.emit("INC     R0")                   # 0x0015 MATH_RES_LO
            self.emit("LD      R1, (R0)")
            self.emit("RRET")
            self.emit_raw("")

        # Optional Hardware FPU16 Accelerator runtime helpers & CPU_CAPS.b4 guard (--hw-fpu)
        if self.hw_fpu:
            self.emit_raw("; --- Hardware FPU16 Accelerator Runtime (--hw-fpu, MMIO 0x0030-0x0034) ---")
            if "main" in self.functions:
                self.emit_raw("_act4_require_hw_fpu:")
                self.emit("RPUSH   R0")
                self.emit("LOAD16  R0, 0x001C")       # CPU_CAPS
                self.emit("LD      R1, (R0)")
                self.emit("LOAD16  R0, 0x0010")       # CAP_FPU = 0x0010 (bit 4)
                self.emit("AND     R1, R0")
                self.emit("LOAD16  R0, _act4_hw_fpu_missing")
                self.emit("JMP.Z   R0, R1")
                self.emit("RRET")
                self.emit_raw("_act4_hw_fpu_missing:")
                use_sys_con = (
                    self.no_preamble
                    and "sys_puts" in self.functions
                    and (reachable is None or "sys_puts" in reachable)
                    and len(self.functions["sys_puts"].params) == 1
                )
                if use_sys_con:
                    fn_wc = self.functions["sys_puts"]
                    self.emit("LOAD16  R1, _act4_hw_fpu_err_msg")
                    self.emit(f"LOAD16  R0, _sys_puts_{fn_wc.params[0][0]}")
                    self.emit("LD      (R0), R1")
                    self.emit("RCALL   _sys_puts")
                else:
                    self.emit("LOAD16  R0, 0x001C")       # Check CAP_UART (bit 2) before direct UART print
                    self.emit("LD      R1, (R0)")
                    self.emit("LD      R0, 4")
                    self.emit("AND     R1, R0")
                    self.emit("LOAD16  R0, _act4_hw_fpu_exit")
                    self.emit("JMP.Z   R0, R1")
                    self.emit("LOAD16  R2, _act4_hw_fpu_err_msg")
                    self.emit_raw("_act4_hw_fpu_puts:")
                    self.emit("LD      R3, (R2++)")
                    self.emit("BYTE_GET_LO R1, R3")
                    self.emit("LOAD16  R0, _act4_hw_fpu_exit")
                    self.emit("JMP.Z   R0, R1")
                    self.emit("PUTC    R1")
                    self.emit("BYTE_GET_HI R1, R3")
                    self.emit("LOAD16  R0, _act4_hw_fpu_exit")
                    self.emit("JMP.Z   R0, R1")
                    self.emit("PUTC    R1")
                    self.emit("LOAD16  R0, _act4_hw_fpu_puts")
                    self.emit("JMP     R0")
                self.emit_raw("_act4_hw_fpu_exit:")
                if self.no_preamble:
                    self.emit("RPOP    R0")
                    self.emit("LD      R0, 1")
                    self.emit("LD      R1, R0")
                    self.emit("LOAD16  R0, _ACT4_RET")
                    self.emit("JMP     R0")
                else:
                    self.emit("LD      R0, 1")
                    self.emit("LD      R1, R0")
                    self.emit_raw("_act4_hw_fpu_halt:")
                    self.emit("LOAD16  R0, _act4_hw_fpu_halt")
                    self.emit("JMP     R0")
                self.emit_raw("")

            if self.uses_fpu_ops:
                for op_name in sorted(self.uses_fpu_ops):
                    opc = FPU_HW_OPCODES[op_name]
                    self.emit_raw(f"_ACT4_FPU_{op_name}:")
                    self.emit("RPUSH   R0")
                    if opc == 0:
                        self.emit("LD0     R3")
                    else:
                        self.emit(f"LD      R0, {opc}")
                        self.emit("LD      R3, R0")
                    self.emit("LOAD16  R0, _ACT4_FPU_EXEC")
                    self.emit("JMP     R0")
                self.emit_raw("_ACT4_FPU_EXEC:")
                self.emit("LOAD16  R0, 0x0030")           # FPU_A
                self.emit("LD      (R0), R1")
                self.emit("INC     R0")                   # 0x0031 FPU_B
                self.emit("LD      (R0), R2")
                self.emit("INC     R0")                   # 0x0032 FPU_CMD_STAT
                self.emit("LD      (R0), R3")
                self.emit("LD0     R2")
                self.emit("INC     R2")                   # R2 = 1 (busy mask; R0 remains 0x0032)
                self.emit_raw("_ACT4_FPU_WAIT:")
                self.emit("LD      R1, (R0)")
                self.emit("AND     R1, R2")
                self.emit("LOAD16  R3, _ACT4_FPU_DONE")
                self.emit("JMP.Z   R3, R1")
                self.emit("LOAD16  R3, _ACT4_FPU_WAIT")
                self.emit("JMP     R3")
                self.emit_raw("_ACT4_FPU_DONE:")
                self.emit("INC     R0")                   # 0x0033 FPU_RES
                self.emit("LD      R1, (R0)")
                self.emit("RRET")
                self.emit_raw("")

        # Optional Hardware FP4x4 Accelerator runtime helpers & CPU_CAPS.b11 guard (--hw-fp4)
        if self.hw_fp4:
            self.emit_raw("; --- Hardware FP4x4 Accelerator Runtime (--hw-fp4, MMIO 0x0038-0x003C) ---")
            if "main" in self.functions:
                self.emit_raw("_act4_require_hw_fp4:")
                self.emit("RPUSH   R0")
                self.emit("LOAD16  R0, 0x001C")           # CPU_CAPS
                self.emit("LD      R1, (R0)")
                self.emit("LOAD16  R0, 0x0800")           # CAP_FP4 = 0x0800 (bit 11)
                self.emit("AND     R1, R0")
                self.emit("LOAD16  R0, _act4_hw_fp4_missing")
                self.emit("JMP.Z   R0, R1")
                self.emit("RRET")
                self.emit_raw("_act4_hw_fp4_missing:")
                use_sys_con = (
                    self.no_preamble
                    and "sys_puts" in self.functions
                    and (reachable is None or "sys_puts" in reachable)
                    and len(self.functions["sys_puts"].params) == 1
                )
                if use_sys_con:
                    fn_wc = self.functions["sys_puts"]
                    self.emit("LOAD16  R1, _act4_hw_fp4_err_msg")
                    self.emit(f"LOAD16  R0, _sys_puts_{fn_wc.params[0][0]}")
                    self.emit("LD      (R0), R1")
                    self.emit("RCALL   _sys_puts")
                else:
                    self.emit("LOAD16  R0, 0x001C")       # Check CAP_UART (bit 2)
                    self.emit("LD      R1, (R0)")
                    self.emit("LD      R0, 4")
                    self.emit("AND     R1, R0")
                    self.emit("LOAD16  R0, _act4_hw_fp4_exit")
                    self.emit("JMP.Z   R0, R1")
                    self.emit("LOAD16  R2, _act4_hw_fp4_err_msg")
                    self.emit_raw("_act4_hw_fp4_puts:")
                    self.emit("LD      R3, (R2++)")
                    self.emit("BYTE_GET_LO R1, R3")
                    self.emit("LOAD16  R0, _act4_hw_fp4_exit")
                    self.emit("JMP.Z   R0, R1")
                    self.emit("PUTC    R1")
                    self.emit("BYTE_GET_HI R1, R3")
                    self.emit("LOAD16  R0, _act4_hw_fp4_exit")
                    self.emit("JMP.Z   R0, R1")
                    self.emit("PUTC    R1")
                    self.emit("LOAD16  R0, _act4_hw_fp4_puts")
                    self.emit("JMP     R0")
                self.emit_raw("_act4_hw_fp4_exit:")
                if self.no_preamble:
                    self.emit("RPOP    R0")
                    self.emit("LD      R0, 1")
                    self.emit("LD      R1, R0")
                    self.emit("LOAD16  R0, _ACT4_RET")
                    self.emit("JMP     R0")
                else:
                    self.emit("LD      R0, 1")
                    self.emit("LD      R1, R0")
                    self.emit_raw("_act4_hw_fp4_halt:")
                    self.emit("LOAD16  R0, _act4_hw_fp4_halt")
                    self.emit("JMP     R0")
                self.emit_raw("")

            if self.uses_fp4_ops:
                for op_name in sorted(self.uses_fp4_ops):
                    opc = FP4_HW_OPCODES[op_name]
                    self.emit_raw(f"_ACT4_FP4_{op_name}:")
                    self.emit("RPUSH   R0")
                    if opc == 0:
                        self.emit("LD0     R3")
                    else:
                        self.emit(f"LD      R0, {opc}")
                        self.emit("LD      R3, R0")
                    self.emit("LOAD16  R0, _ACT4_FP4_EXEC1")
                    self.emit("JMP     R0")
                self.emit_raw("_ACT4_FP4_EXEC1:")
                self.emit("LOAD16  R0, 0x0038")           # FP4_A
                self.emit("LD      (R0), R1")
                self.emit("INC     R0")                   # 0x0039 FP4_B
                self.emit("LD      (R0), R2")
                self.emit("INC     R0")                   # 0x003A FP4_CMD_STAT
                self.emit("LD      (R0), R3")
                self.emit("INC     R0")                   # 0x003B FP4_RES (1-cycle ready)
                self.emit("LD      R1, (R0)")
                self.emit("RRET")
                self.emit_raw("")

            if self.uses_fp4_dot_acc:
                self.emit_raw("_ACT4_FP4_DOT_ACC:")
                self.emit("RPUSH   R0")
                self.emit("LOAD16  R0, 0x003C")           # FP4_ACC = acc (R1)
                self.emit("LD      (R0), R1")
                self.emit("RCALL   _ACT4_APOP_R1")        # pop B
                self.emit("LOAD16  R0, 0x0039")           # FP4_B
                self.emit("LD      (R0), R1")
                self.emit("RCALL   _ACT4_APOP_R1")        # pop A
                self.emit("LOAD16  R0, 0x0038")           # FP4_A
                self.emit("LD      (R0), R1")
                self.emit("LD      R0, 8")                # cmdDotAcc = 8
                self.emit("LD      R3, R0")
                self.emit("LOAD16  R0, 0x003A")           # FP4_CMD_STAT
                self.emit("LD      (R0), R3")
                self.emit("LD0     R2")
                self.emit("INC     R2")                   # R2 = 1 (busy mask)
                self.emit_raw("_ACT4_FP4_WAIT:")
                self.emit("LD      R1, (R0)")
                self.emit("AND     R1, R2")
                self.emit("LOAD16  R3, _ACT4_FP4_DONE")
                self.emit("JMP.Z   R3, R1")
                self.emit("LOAD16  R3, _ACT4_FP4_WAIT")
                self.emit("JMP     R3")
                self.emit_raw("_ACT4_FP4_DONE:")
                self.emit("LOAD16  R0, 0x003C")           # FP4_ACC
                self.emit("LD      R1, (R0)")
                self.emit("RRET")
                self.emit_raw("")

            if self.uses_fp4_pack4:
                self.emit_raw("_ACT4_FP4_PACK4:")
                self.emit("RPUSH   R0")
                self.emit("LOAD16  R0, 0x0038")           # FP4_A = f3
                self.emit("LD      (R0), R1")
                self.emit("LOAD16  R0, 0x003A")           # (3<<4)|0xB = 0x003B
                self.emit("LOAD16  R2, 0x003B")
                self.emit("LD      (R0), R2")
                self.emit("RCALL   _ACT4_APOP_R1")        # f2
                self.emit("LOAD16  R0, 0x0038")
                self.emit("LD      (R0), R1")
                self.emit("LOAD16  R0, 0x003A")           # (2<<4)|0xB = 0x002B
                self.emit("LOAD16  R2, 0x002B")
                self.emit("LD      (R0), R2")
                self.emit("RCALL   _ACT4_APOP_R1")        # f1
                self.emit("LOAD16  R0, 0x0038")
                self.emit("LD      (R0), R1")
                self.emit("LOAD16  R0, 0x003A")           # (1<<4)|0xB = 0x001B
                self.emit("LOAD16  R2, 0x001B")
                self.emit("LD      (R0), R2")
                self.emit("RCALL   _ACT4_APOP_R1")        # f0
                self.emit("LOAD16  R0, 0x0038")
                self.emit("LD      (R0), R1")
                self.emit("LOAD16  R0, 0x003A")           # (0<<4)|0xB = 0x000B
                self.emit("LOAD16  R2, 0x000B")
                self.emit("LD      (R0), R2")
                self.emit("INC     R0")                   # 0x003B FP4_RES
                self.emit("LD      R1, (R0)")
                self.emit("RRET")
                self.emit_raw("")

        # Pure-register FP4x4 lane pack/splat helpers (work identically with or without --hw-fp4)
        if self.uses_fp4_splat:
            self.emit_raw("_ACT4_FP4_SPLAT:")
            self.emit("RPUSH   R0")
            self.emit("LD      R0, 15")
            self.emit("AND     R1, R0")
            self.emit("LD      R2, R1")
            for _ in range(4):
                self.emit("SHIFT.L R2")
            self.emit("OR      R1, R2")
            self.emit("LD      R2, R1")
            for _ in range(8):
                self.emit("SHIFT.L R2")
            self.emit("OR      R1, R2")
            self.emit("RRET")
            self.emit_raw("")

        if self.uses_fp4_pack4_nibs:
            self.emit_raw("_ACT4_FP4_PACK4_NIBS:")
            self.emit("RPUSH   R0")
            self.emit("LD      R0, 15")
            self.emit("AND     R1, R0")
            self.emit("LD      R3, R1")                   # R3 = n3
            self.emit("RCALL   _ACT4_APOP_R1")            # n2
            self.emit("LD      R0, 15")
            self.emit("AND     R1, R0")
            for _ in range(4):
                self.emit("SHIFT.L R3")
            self.emit("OR      R3, R1")
            self.emit("RCALL   _ACT4_APOP_R1")            # n1
            self.emit("LD      R0, 15")
            self.emit("AND     R1, R0")
            for _ in range(4):
                self.emit("SHIFT.L R3")
            self.emit("OR      R3, R1")
            self.emit("RCALL   _ACT4_APOP_R1")            # n0
            self.emit("LD      R0, 15")
            self.emit("AND     R1, R0")
            for _ in range(4):
                self.emit("SHIFT.L R3")
            self.emit("OR      R1, R3")
            self.emit("RRET")
            self.emit_raw("")

        # First-Class CSP Runtime Helpers (emitted lazily only when referenced)
        if self.uses_csp_send:
            self.emit_raw("; --- CSP Hardware NoC Send (R1=ch [b15:mbox, b7:0:dst], R2=val) ---")
            self.emit_raw("_ACT4_CSP_SEND:")
            self.emit("RPUSH   R0")
            self.emit("LOAD16  R3, 0x00FF")
            self.emit("AND     R3, R1")
            self.emit("LOAD16  R0, 0x0021")           # NOC_DST_CORE
            self.emit("LD      (R0), R3")
            self.emit_raw("_ACT4_CSP_SEND_WAIT:")
            self.emit("LOAD16  R0, 0x0023")           # NOC_STAT
            self.emit("LD      R3, (R0)")
            self.emit("LD      R0, 4")                # bit 2 = tx_ready
            self.emit("AND     R3, R0")
            self.emit("LOAD16  R0, _ACT4_CSP_SEND_WAIT")
            self.emit("JMP.Z   R0, R3")
            self.emit("LOAD16  R0, _ACT4_CSP_SEND_MBOX")
            self.emit("JMP.M   R0, R1")               # b15=1 -> MBOX Trap 14 doorbell
            self.emit("LOAD16  R0, 0x0020")           # NOC_TX_DATA
            self.emit("LD      (R0), R2")
            self.emit("RRET")
            self.emit_raw("_ACT4_CSP_SEND_MBOX:")
            self.emit("LOAD16  R0, 0x0025")           # NOC_MBOX_SEND
            self.emit("LD      (R0), R2")
            self.emit("RRET")
            self.emit_raw("")

        if self.uses_csp_recv:
            self.emit_raw("; --- CSP Hardware NoC Blocking Recv (R1=ch [b15:mbox] -> R1=word) ---")
            self.emit_raw("_ACT4_CSP_RECV:")
            self.emit("RPUSH   R0")
            self.emit("LOAD16  R0, _ACT4_CSP_RECV_MB_WAIT")
            self.emit("JMP.M   R0, R1")
            self.emit_raw("_ACT4_CSP_RECV_RX_WAIT:")
            self.emit("LOAD16  R0, 0x0023")           # NOC_STAT
            self.emit("LD      R2, (R0)")
            self.emit("LD      R0, 1")                # bit 0 = rx_not_empty
            self.emit("AND     R2, R0")
            self.emit("LOAD16  R0, _ACT4_CSP_RECV_RX_WAIT")
            self.emit("JMP.Z   R0, R2")
            self.emit("LOAD16  R0, 0x0022")           # NOC_RX_DATA
            self.emit("LD      R1, (R0)")
            self.emit("RRET")
            self.emit_raw("_ACT4_CSP_RECV_MB_WAIT:")
            self.emit("LOAD16  R0, 0x0023")           # NOC_STAT
            self.emit("LD      R2, (R0)")
            self.emit("LOAD16  R0, 0x0010")           # bit 4 = mbox_valid
            self.emit("AND     R2, R0")
            self.emit("LOAD16  R0, _ACT4_CSP_RECV_MB_WAIT")
            self.emit("JMP.Z   R0, R2")
            self.emit("LOAD16  R0, 0x0026")           # NOC_MBOX_DATA
            self.emit("LD      R1, (R0)")
            self.emit("RRET")
            self.emit_raw("")

        if self.uses_csp_try_recv:
            self.emit_raw("; --- CSP Non-Blocking Try-Recv for select (R1=ch -> R2=ready, R1=word) ---")
            self.emit_raw("_ACT4_CSP_TRY_RECV:")
            self.emit("RPUSH   R0")
            self.emit("LOAD16  R0, _ACT4_CSP_TRY_MBOX")
            self.emit("JMP.M   R0, R1")
            self.emit("LOAD16  R0, 0x0023")           # NOC_STAT
            self.emit("LD      R2, (R0)")
            self.emit("LD      R0, 1")                # bit 0 = rx_not_empty
            self.emit("AND     R2, R0")
            self.emit("LOAD16  R0, _ACT4_CSP_TRY_EMPTY")
            self.emit("JMP.Z   R0, R2")
            self.emit("LOAD16  R0, 0x0022")           # NOC_RX_DATA
            self.emit("LD      R1, (R0)")
            self.emit("LD0     R2")
            self.emit("INC     R2")
            self.emit("RRET")
            self.emit_raw("_ACT4_CSP_TRY_MBOX:")
            self.emit("LOAD16  R0, 0x0023")           # NOC_STAT
            self.emit("LD      R2, (R0)")
            self.emit("LOAD16  R0, 0x0010")           # bit 4 = mbox_valid
            self.emit("AND     R2, R0")
            self.emit("LOAD16  R0, _ACT4_CSP_TRY_EMPTY")
            self.emit("JMP.Z   R0, R2")
            self.emit("LOAD16  R0, 0x0026")           # NOC_MBOX_DATA
            self.emit("LD      R1, (R0)")
            self.emit("LD0     R2")
            self.emit("INC     R2")
            self.emit("RRET")
            self.emit_raw("_ACT4_CSP_TRY_EMPTY:")
            self.emit("LD0     R2")
            self.emit("RRET")
            self.emit_raw("")

        if self.uses_csp_spawn:
            self.emit_raw("; --- CSP MR4OS Worker Spawn (R1=asciz path/args -> R1=worker chan or 0) ---")
            self.emit_raw("_ACT4_CSP_SPAWN:")
            self.emit("RPUSH   R0")
            self.emit("RPUSH   R1")                   # save string ptr
            self.emit("LD      R2, R1")               # scan ptr
            self.emit("LD0     R3")                   # word_len
            self.emit_raw("_ACT4_CSP_SPAWN_LEN:")
            self.emit("LD      R1, (R2)")
            self.emit("INC     R2")
            self.emit("INC     R3")
            self.emit("LOAD16  R0, 0x00FF")
            self.emit("AND     R0, R1")
            self.emit("LOAD16  R1, _ACT4_CSP_SPAWN_CALL")
            self.emit("JMP.Z   R1, R0")
            self.emit("DEC     R2")
            self.emit("LD      R1, (R2)")
            self.emit("INC     R2")
            self.emit("LOAD16  R0, 0xFF00")
            self.emit("AND     R0, R1")
            self.emit("LOAD16  R1, _ACT4_CSP_SPAWN_CALL")
            self.emit("JMP.Z   R1, R0")
            self.emit("LOAD16  R0, _ACT4_CSP_SPAWN_LEN")
            self.emit("JMP     R0")
            self.emit_raw("_ACT4_CSP_SPAWN_CALL:")
            self.emit("RPOP    R1")                   # R1 = string ptr
            self.emit("LD      R2, R3")               # R2 = word_len
            self.emit("LD0     R3")
            self.emit("LD0     R0")
            self.emit("INC     R0")
            self.emit("TRAP    R0, 0x11")             # SYS_SPAWN -> R1=status, R2=pid
            self.emit("LOAD16  R0, _ACT4_CSP_SPAWN_OK")
            self.emit("JMP.Z   R0, R1")
            self.emit("LD0     R1")
            self.emit("RRET")
            self.emit_raw("_ACT4_CSP_SPAWN_OK:")
            self.emit("LD      R1, R2")
            self.emit("RRET")
            self.emit_raw("")

        # Collect all symbols referenced in emitted code (comments stripped) for
        # whole-program DCE of globals, string literals, scratch slots, and M4R_LIB.asm.
        referenced_syms = self._collect_asm_symbol_refs(self.asm)

        # Fixed-point closure over reachable global initializers (e.g. pointer tables & const arrays)
        if reachable is not None:
            changed = True
            while changed:
                changed = False
                for gname, decl in self.global_vars.items():
                    if (decl.is_const and decl.typ.array_size is None) or decl.address is not None:
                        continue
                    glbl = f"_{gname}"
                    if glbl not in referenced_syms:
                        continue
                    for init_e in (decl.array_inits or []) + ([decl.init_expr] if decl.init_expr is not None else []):
                        sym, _ = self.eval_global_init_word(init_e)
                        if sym is not None and sym not in referenced_syms:
                            referenced_syms.add(sym)
                            changed = True

        self.emit_raw("; ==============================================================================")
        self.emit_raw("; Standard Runtime Library (selective linking; placed before .bss)")
        self.emit_raw("; ==============================================================================")
        lib_asm_start = len(self.asm)
        lib_emitted, lib_total = self._emit_selective_m4r_lib(referenced_syms, prune=(reachable is not None))
        lib_words = self._estimate_asm_words(self.asm[lib_asm_start:])
        self.emit_raw("")

        # Initialized Non-Zero Global Data (.data) + String Literals (.rodata)
        self.emit_raw("; ==============================================================================")
        self.emit_raw("; Initialized Data (.data) & String Literals (.rodata)")
        self.emit_raw("; ==============================================================================")

        bss_globals: List[Tuple[str, int]] = []
        for i in range(8):
            lbl = f"_act4_arg{i}"
            if reachable is None or lbl in referenced_syms:
                bss_globals.append((lbl, 1))
        for i in range(8):
            lbl = f"_act4_t{i}"
            if reachable is None or lbl in referenced_syms:
                bss_globals.append((lbl, 1))
        for i in range(self.max_switch_depth):
            bss_globals.append((f"_act4_sw_{i}", 1))

        data_words = 0
        emitted_globals = 0
        pruned_globals = 0
        for name, decl in self.global_vars.items():
            if decl.is_const or decl.address is not None:
                continue
            lbl = f"_{name}"
            if reachable is not None and lbl not in referenced_syms:
                pruned_globals += 1
                continue
            emitted_globals += 1
            if decl.array_inits is not None:
                items = [self.eval_global_init_word(e) for e in decl.array_inits]
                if any(sym is not None or v != 0 for sym, v in items):
                    inits = [sym if sym is not None else f"0x{v:04X}" for sym, v in items]
                    self.emit_raw(f"{lbl}: .word " + ", ".join(inits))
                    data_words += len(items)
                else:
                    bss_globals.append((lbl, len(items)))
            elif decl.typ.array_size is not None:
                sz = decl.typ.word_size(self.structs)
                bss_globals.append((lbl, sz))
            elif decl.init_expr is not None:
                sym, v = self.eval_global_init_word(decl.init_expr)
                if sym is not None:
                    self.emit_raw(f"{lbl}: .word {sym}")
                    data_words += 1
                elif v != 0:
                    self.emit_raw(f"{lbl}: .word 0x{v:04X}")
                    data_words += 1
                else:
                    bss_globals.append((lbl, 1))
            else:
                sz = decl.typ.word_size(self.structs)
                bss_globals.append((lbl, sz))

        live_strings: List[Tuple[str, str]] = []
        pruned_strings = 0
        for lbl, s in self.string_literals:
            if reachable is None or lbl in referenced_syms:
                live_strings.append((lbl, s))
            else:
                pruned_strings += 1

        rodata_words = 0
        # Const arrays (ROM lookup tables): always emitted in .rodata (0 BSS words)
        const_arrays_emitted = False
        for name, decl in self.global_vars.items():
            if not (decl.is_const and decl.typ.array_size is not None):
                continue
            lbl = f"_{name}"
            if reachable is not None and lbl not in referenced_syms:
                pruned_globals += 1
                continue
            if not const_arrays_emitted:
                self.emit_raw("")
                self.emit_raw("; --- Const Lookup Tables (.rodata, 0 BSS) ---")
                const_arrays_emitted = True
            emitted_globals += 1
            items = [self.eval_global_init_word(e) for e in (decl.array_inits or [])]
            while len(items) < decl.typ.array_size:
                items.append((None, 0))
            inits = [sym if sym is not None else f"0x{v:04X}" for sym, v in items]
            self.emit_raw(".align")
            self.emit_raw(f"{lbl}: .word " + ", ".join(inits))
            rodata_words += len(items)

        if live_strings or ((self.hw_math or self.hw_fpu or self.hw_fp4) and "main" in self.functions):
            self.emit_raw("")
            self.emit_raw("; --- String Literals ---")
            for lbl, s in live_strings:
                clean_s = s.replace('"', '\\"')
                self.emit_raw(f'{lbl}: .asciz "{clean_s}"')
                rodata_words += (len(s) // 2) + 1
            if self.hw_math and "main" in self.functions:
                self.emit_raw('_act4_hw_math_err_msg: .asciz "\\r\\nERR: CPU lacks HW Math Accelerator (CPU_CAPS.b3=0)\\r\\n"')
                rodata_words += 29
            if self.hw_fpu and "main" in self.functions:
                self.emit_raw('_act4_hw_fpu_err_msg: .asciz "\\r\\nERR: CPU lacks HW FPU16 Accelerator (CPU_CAPS.b4=0)\\r\\n"')
                rodata_words += 30
            if self.hw_fp4 and "main" in self.functions:
                self.emit_raw('_act4_hw_fp4_err_msg: .asciz "\\r\\nERR: CPU lacks HW FP4x4 Accelerator (CPU_CAPS.b11=0)\\r\\n"')
                rodata_words += 31

        # Trailing Zero-Initialized Storage (.bss) via .resw (trimmed from binary on disk!)
        self.emit_raw("")
        self.emit_raw("; ==============================================================================")
        self.emit_raw("; Uninitialized / Zero-Initialized Storage (.bss - trimmed from disk image)")
        self.emit_raw("; ==============================================================================")
        self.emit(".align")
        self.emit_raw("_act4_bss_start:")
        bss_off: Dict[str, int] = {}
        bss_cursor = 0
        bss_global_words = 0
        for lbl, sz in bss_globals:
            bss_off[lbl] = bss_cursor
            self.emit_raw(f"{lbl}: .resw {sz}")
            bss_cursor += sz
            bss_global_words += sz
        bss_local_words = 0
        for lbl, sz in self.bss_entries:
            bss_off[lbl] = bss_cursor
            self.emit_raw(f"{lbl}: .resw {sz}")
            bss_cursor += sz
            bss_local_words += sz
        self.emit_raw("_act4_bss_end:")
        if self.reloc_to is not None:
            self.emit_raw(".dephase")

        if self.optimize and bss_off:
            self.asm = self._optimize_bss_r0_deltas(self.asm, bss_off)

        total_code_words = sum(cw for _, cw, _ in self.func_metrics) + lib_words
        total_bss_words = bss_global_words + bss_local_words
        self.size_stats = {
            "org": self.org,
            "emitted_funcs": emitted_funcs,
            "pruned_funcs": pruned_funcs,
            "emitted_globals": emitted_globals,
            "pruned_globals": pruned_globals,
            "emitted_strings": len(live_strings),
            "pruned_strings": pruned_strings,
            "lib_emitted": lib_emitted,
            "lib_total": lib_total,
            "code_words": total_code_words,
            "lib_words": lib_words,
            "data_words": data_words,
            "rodata_words": rodata_words,
            "bss_global_words": bss_global_words,
            "bss_local_words": bss_local_words,
            "bss_words": total_bss_words,
            "est_end": self.org + total_code_words + data_words + rodata_words + total_bss_words,
        }
        return "\n".join(self.asm) + "\n"

    @staticmethod
    def _optimize_bss_r0_deltas(asm_lines: List[str], bss_off: Dict[str, int]) -> List[str]:
        """Post-BSS -O1 peephole: replace adjacent-BSS `LOAD16 R0, sym` with `INC/DEC R0`."""
        load_r0_re = re.compile(r"^(\s*)LOAD16\s+R0,\s+(_[A-Za-z0-9_]+)\s*$")
        # Strict whitelist of single instructions guaranteed never to modify R0
        safe_non_r0_re = re.compile(
            r"^\s*(?:"
            r"LD\s+\(R[0-3]\),\s*R[1-3]|"
            r"LD\s+R[1-3],\s*(?:\(R[0-3]\)|\(R[1-3]\+\+\)|R[0-3]|-?(?:0x[0-9A-Fa-f]+|\d+))|"
            r"LD0\s+R[1-3]|"
            r"LOAD16\s+R[1-3],\s*\S+|"
            r"PUSH8\s+R[1-3],\s*.+|"
            r"(?:INC|DEC|SHIFT\.L|SHIFT\.R)\s+R[1-3]|"
            r"(?:ADD|SUB|AND|OR|XOR)\s+R[1-3],\s*R[0-3]"
            r")\s*$"
        )
        out: List[str] = []
        r0_off: Optional[int] = None
        for raw in asm_lines:
            code = raw.split(";", 1)[0]
            stripped = code.strip()
            if not stripped:
                out.append(raw)
                continue
            m = load_r0_re.match(code)
            if m:
                indent, sym = m.group(1), m.group(2)
                target = bss_off.get(sym)
                if target is not None:
                    if r0_off is not None:
                        delta = target - r0_off
                        if delta == 0:
                            r0_off = target
                            continue
                        if delta == 1:
                            out.append(f"{indent}INC     R0")
                            r0_off = target
                            continue
                        if delta == -1:
                            out.append(f"{indent}DEC     R0")
                            r0_off = target
                            continue
                        if delta == 2:
                            out.append(f"{indent}INC     R0")
                            out.append(f"{indent}INC     R0")
                            r0_off = target
                            continue
                        if delta == -2:
                            out.append(f"{indent}DEC     R0")
                            out.append(f"{indent}DEC     R0")
                            r0_off = target
                            continue
                    r0_off = target
                else:
                    r0_off = None
                out.append(raw)
                continue
            if not safe_non_r0_re.match(code):
                r0_off = None
            out.append(raw)
        return out

    @staticmethod
    def _collect_asm_symbol_refs(lines: List[str]) -> set:
        refs: set = set()
        ident_re = re.compile(r"\b[A-Za-z_][A-Za-z0-9_]*\b")
        for raw in lines:
            code = raw.split(";", 1)[0]
            if not code.strip():
                continue
            # Strip label definition prefix (e.g. `_foo:`) so definitions alone don't count as uses
            s = code.strip()
            if s.endswith(":") and " " not in s and "\t" not in s:
                continue
            if ":" in code:
                lhs, rhs = code.split(":", 1)
                if re.match(r"^\s*[A-Za-z_][A-Za-z0-9_]*\s*$", lhs):
                    code = rhs
            for m in ident_re.findall(code):
                refs.add(m)
        return refs

    def _find_lib_file(self, filename: str) -> Optional[str]:
        candidates = list(self.include_dirs)
        repo_lib = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "lib")
        if repo_lib not in candidates:
            candidates.append(repo_lib)
        for d in candidates:
            p = os.path.join(d, filename)
            if os.path.isfile(p):
                return p
        return None

    def _emit_selective_m4r_lib(self, referenced_syms: set, prune: bool = True) -> Tuple[List[str], int]:
        lib_path = self._find_lib_file("M4R_LIB.asm")
        if not prune or lib_path is None:
            self.emit_raw('.include "M4R_LIB.asm"')
            return (["ALL"], 1)

        with open(lib_path, "r", encoding="utf-8") as fh:
            raw_lines = fh.read().splitlines()

        sections: List[Tuple[str, List[str]]] = []
        cur_sec: Optional[str] = None
        cur_lines: List[str] = []
        for ln in raw_lines:
            m = re.match(r"^\s*;\s*@SEC\s+([A-Za-z_][A-Za-z0-9_]*)\s*$", ln)
            if m:
                if cur_sec is not None:
                    sections.append((cur_sec, cur_lines))
                cur_sec = m.group(1)
                cur_lines = []
            elif cur_sec is not None:
                # Keep non-comment instructions/labels (drop comment banners for lean output)
                code_part = ln.split(";", 1)[0].rstrip()
                if code_part.strip():
                    cur_lines.append(code_part)
        if cur_sec is not None:
            sections.append((cur_sec, cur_lines))

        if not sections:
            self.emit_raw('.include "M4R_LIB.asm"')
            return (["ALL"], 1)

        # Map every defined label inside M4R_LIB.asm to its owning section
        label_to_sec: Dict[str, str] = {}
        sec_map: Dict[str, List[str]] = {}
        for sec_name, slines in sections:
            sec_map[sec_name] = slines
            for sl in slines:
                lm = re.match(r"^\s*([A-Za-z_][A-Za-z0-9_]*):", sl)
                if lm:
                    label_to_sec[lm.group(1)] = sec_name

        # Compute exact transitive closure of needed sections
        needed: set = set()
        worklist: List[str] = []
        for sym in referenced_syms:
            owner = label_to_sec.get(sym)
            if owner is not None and owner not in needed:
                needed.add(owner)
                worklist.append(owner)

        while worklist:
            sec_name = worklist.pop()
            sec_refs = self._collect_asm_symbol_refs(sec_map[sec_name])
            for sym in sec_refs:
                owner = label_to_sec.get(sym)
                if owner is not None and owner not in needed:
                    needed.add(owner)
                    worklist.append(owner)

        emitted_names: List[str] = []
        if needed:
            self.emit_raw(".align")
            for sec_name, slines in sections:
                if sec_name in needed:
                    emitted_names.append(sec_name)
                    self.emit_raw(f"; @SEC {sec_name}")
                    for sl in slines:
                        self.emit_raw(sl)
        else:
            self.emit_raw("; (no M4R_LIB routines referenced)")
        return (emitted_names, len(sections))

    @staticmethod
    def _estimate_asm_words(lines: List[str]) -> int:
        # Word-aligned instruction byte estimator for MicroRISC4 assembly (for --size-report)
        pos = 0
        for raw in lines:
            s = raw.split(";", 1)[0].strip()
            if not s:
                continue
            if s.endswith(":") or s.startswith(".align"):
                if pos & 1:
                    pos += 1
                continue
            if s.startswith("."):
                continue
            op = s.split(None, 1)[0].upper()
            if op in ("LOAD16",):
                if pos & 1:
                    pos += 1
                pos += 4
            elif op in ("PUSH8", "TRAP", "LINK"):
                if pos & 1:
                    pos += 1
                pos += 2
            elif op in ("RCALL",):
                if pos & 1:
                    pos += 1
                pos += 6
            elif op in ("RPUSH", "RPOP", "APUSH", "APOP"):
                pos += 10
            elif op in ("RRET",):
                pos += 11
            elif op in ("NOT",):
                pos += 5
            elif op in ("NEG",):
                pos += 6
            elif op in ("SWAP",):
                pos += 3
            elif op in ("BYTE_GET_LO", "BYTE_GET_HI", "BYTE_SET_LO", "BYTE_SET_HI"):
                pos += 7
            else:
                pos += 1
        return (pos + 1) // 2

    def format_size_report(self) -> str:
        st = self.size_stats
        if not st:
            return ""
        asp_limit = 0xFAFF
        headroom = asp_limit - st["est_end"]
        out = [
            "=== ACT4C Size Report ===",
            f"  Functions : {st['emitted_funcs']} emitted, {st['pruned_funcs']} pruned",
            f"  Globals   : {st['emitted_globals']} emitted, {st['pruned_globals']} pruned",
            f"  Strings   : {st['emitted_strings']} emitted, {st['pruned_strings']} pruned",
            f"  M4R_LIB   : {len(st['lib_emitted'])}/{st['lib_total']} sections ({', '.join(st['lib_emitted']) or 'none'})",
            f"  Est. Words: code~{st['code_words']}w (M4R_LIB~{st['lib_words']}w), "
            f"data={st['data_words']}w, rodata={st['rodata_words']}w, "
            f"bss={st['bss_words']}w (globals={st['bss_global_words']}w, locals={st['bss_local_words']}w)",
            f"  Est. End  : ~0x{st['est_end']:04X} (ASP 0xFAFF headroom ~{headroom:+d}w)",
            "  Top functions (est. code + local BSS words):",
        ]
        ranked = sorted(self.func_metrics, key=lambda x: x[1] + x[2], reverse=True)[:12]
        for fname, cw, bw in ranked:
            out.append(f"    {cw + bw:5d}w  (code~{cw:4d}w, bss={bw:3d}w)  {fname}")
        return "\n".join(out)

    def compute_reachable_functions(self) -> Optional[set]:
        if "main" not in self.functions:
            return None
        reachable = {"main"}
        reachable.update(self.trap_bindings.values())
        if (self.hw_math or self.hw_fpu or self.hw_fp4) and self.no_preamble and "sys_puts" in self.functions:
            reachable.add("sys_puts")
        if not self.hw_fpu:
            # Preserve software FP16 backend helpers if imported and any f16 op is reachable
            for fname in self.functions:
                if fname.startswith("fp16_soft_"):
                    reachable.add(fname)
        if not self.hw_fp4:
            # Preserve software FP4x4 backend helpers if imported and any fp4/fp4x4 op is reachable
            for fname in self.functions:
                if fname.startswith("fp4x4_soft_") or fname.startswith("fp4_soft_"):
                    reachable.add(fname)
        worklist = list(reachable)

        def collect_refs(node: Any):
            if node is None:
                return
            if isinstance(node, list):
                for item in node:
                    collect_refs(item)
                return
            if isinstance(node, SpawnExpr):
                if isinstance(node.arg_expr, VarRef) and node.arg_expr.name in self.functions:
                    if "fiber_spawn" in self.functions and "fiber_spawn" not in reachable:
                        reachable.add("fiber_spawn")
                        worklist.append("fiber_spawn")
                collect_refs(node.arg_expr)
                return
            if isinstance(node, VarRef):
                if node.name in self.functions and node.name not in reachable:
                    reachable.add(node.name)
                    worklist.append(node.name)
                return
            if isinstance(node, AsmBlock):
                for fname in self.functions:
                    if fname not in reachable and f"_{fname}" in node.asm_text:
                        reachable.add(fname)
                        worklist.append(fname)
                return
            if isinstance(node, ASTNode):
                for val in vars(node).values():
                    if isinstance(val, (ASTNode, list)):
                        collect_refs(val)

        for decl in self.global_vars.values():
            collect_refs(decl.init_expr)
            collect_refs(decl.array_inits)

        while worklist:
            fn_name = worklist.pop()
            fn = self.functions[fn_name]
            for decl in fn.locals_decls:
                collect_refs(decl.init_expr)
                collect_refs(decl.array_inits)
            collect_refs(fn.body)

        return reachable

    def compute_safe_cache_syms(self) -> set:
        """Compute static scalar RAM variable labels safe for basic-block caching.
        Excludes fixed-address MMIO, arrays, structs, and any global mutated by @trap ISRs."""
        isr_written: set = set()
        if self.trap_bindings:
            isr_funcs = set(self.trap_bindings.values())
            worklist = list(isr_funcs)
            while worklist:
                fn_name = worklist.pop()
                fn = self.functions.get(fn_name)
                if fn is None:
                    continue
                def scan_isr(node: Any):
                    if node is None:
                        return
                    if isinstance(node, list):
                        for it in node:
                            scan_isr(it)
                        return
                    if isinstance(node, AssignStmt):
                        if isinstance(node.target, VarRef):
                            isr_written.add(node.target.name)
                    elif isinstance(node, IncDecStmt):
                        if isinstance(node.target, VarRef):
                            isr_written.add(node.target.name)
                    elif isinstance(node, VarRef):
                        if node.name in self.functions and node.name not in isr_funcs:
                            isr_funcs.add(node.name)
                            worklist.append(node.name)
                    elif isinstance(node, AsmBlock):
                        for gname in self.global_vars:
                            if f"_{gname}" in node.asm_text:
                                isr_written.add(gname)
                        for fname in self.functions:
                            if fname not in isr_funcs and f"_{fname}" in node.asm_text:
                                isr_funcs.add(fname)
                                worklist.append(fname)
                        return
                    if isinstance(node, ASTNode):
                        for val in vars(node).values():
                            if isinstance(val, (ASTNode, list)):
                                scan_isr(val)
                scan_isr(fn.body)

        safe: set = set()
        def is_scalar_type(td: TypeDesc) -> bool:
            if td.array_size is not None:
                return False
            if td.is_pointer or td.is_func_ptr:
                return True
            return td.base_type in ("u16", "f16", "fp4", "fp4x4", "fp8", "fp8x2", "bf16", "chan")

        for gname, decl in self.global_vars.items():
            if decl.is_const or decl.address is not None:
                continue
            if gname in isr_written:
                continue
            if is_scalar_type(decl.typ):
                safe.add(f"_{gname}")

        for fn in self.functions.values():
            for pname, ptype in fn.params:
                if is_scalar_type(ptype):
                    safe.add(f"_{fn.name}_{pname}")
            for decl in fn.locals_decls:
                if decl.address is not None:
                    continue
                if is_scalar_type(decl.typ):
                    safe.add(f"_{fn.name}_{decl.name}")

        return safe

    def eval_global_init_word(self, expr: Any) -> Tuple[Optional[str], int]:
        if isinstance(expr, StrLit):
            return (expr.label, 0)
        if isinstance(expr, UnaryOp) and expr.op == "&" and isinstance(expr.operand, VarRef):
            target = expr.operand.name
            if target in self.global_vars:
                g = self.global_vars[target]
                if g.address is not None:
                    return (None, g.address & 0xFFFF)
                return (f"_{target}", 0)
            if target in self.functions:
                return (f"_{target}", 0)
        if isinstance(expr, VarRef):
            if expr.name in self.functions:
                return (f"_{expr.name}", 0)
            if expr.name in self.global_vars:
                g = self.global_vars[expr.name]
                if g.typ.array_size is not None:
                    if g.address is not None:
                        return (None, g.address & 0xFFFF)
                    return (f"_{expr.name}", 0)
        return (None, self.eval_const_init(expr) & 0xFFFF)

    def eval_const_init(self, expr: Any) -> int:
        if isinstance(expr, IntLit):
            return expr.val
        if isinstance(expr, FloatLit):
            return expr.bits
        if isinstance(expr, Fp4Lit):
            return expr.bits
        if isinstance(expr, UnaryOp) and expr.op == "-":
            if isinstance(expr.operand, FloatLit) or (isinstance(expr.operand, VarRef) and expr.operand.name in self.f16_constants):
                return (self.eval_const_init(expr.operand) ^ 0x8000) & 0xFFFF
            if (isinstance(expr.operand, Fp4Lit) and expr.operand.is_vec) or (isinstance(expr.operand, VarRef) and expr.operand.name in self.fp4x4_constants):
                return (self.eval_const_init(expr.operand) ^ 0x8888) & 0xFFFF
            if (isinstance(expr.operand, Fp4Lit) and not expr.operand.is_vec) or (isinstance(expr.operand, VarRef) and expr.operand.name in self.fp4_constants):
                return (self.eval_const_init(expr.operand) ^ 0x0008) & 0x000F
            return (-self.eval_const_init(expr.operand)) & 0xFFFF
        if isinstance(expr, ChanCtorExpr):
            v = self.eval_const_init(expr.core_expr) & 0x00FF
            return (v | 0x8000) if expr.is_mbox else v
        if isinstance(expr, VarRef) and expr.name in self.constants:
            return self.constants[expr.name]
        return 0

    def emit_load_const(self, reg: str, val: int):
        val &= 0xFFFF
        if val == 0:
            self.emit(f"LD0     {reg}")
        elif val == 1:
            self.emit(f"LD0     {reg}")
            self.emit(f"INC     {reg}")
        elif val == 0xFFFF:
            self.emit(f"LD0     {reg}")
            self.emit(f"DEC     {reg}")
        elif reg == "R0" and val <= 15:
            self.emit(f"LD      R0, {val}")
        else:
            self.emit(f"LOAD16  {reg}, 0x{val:04X}")

    def get_const_val(self, expr: Expr) -> Optional[int]:
        if isinstance(expr, IntLit):
            return expr.val & 0xFFFF
        if isinstance(expr, FloatLit):
            return expr.bits & 0xFFFF
        if isinstance(expr, Fp4Lit):
            return expr.bits & 0xFFFF
        if isinstance(expr, VarRef) and not self.is_local_var(expr.name) and expr.name in self.constants:
            return self.constants[expr.name] & 0xFFFF
        if self.optimize:
            if isinstance(expr, ChanCtorExpr):
                c = self.get_const_val(expr.core_expr)
                if c is not None:
                    return ((c & 0x00FF) | (0x8000 if expr.is_mbox else 0)) & 0xFFFF
            if isinstance(expr, UnaryOp) and expr.op in ("-", "~", "!"):
                if expr.op == "-" and self.is_f16_expr(expr.operand):
                    v = self.get_const_val(expr.operand)
                    return ((v ^ 0x8000) & 0xFFFF) if v is not None else None
                if expr.op == "-" and self.is_fp4x4_expr(expr.operand):
                    v = self.get_const_val(expr.operand)
                    return ((v ^ 0x8888) & 0xFFFF) if v is not None else None
                if expr.op == "-" and self.is_fp4_expr(expr.operand):
                    v = self.get_const_val(expr.operand)
                    return ((v ^ 0x0008) & 0x000F) if v is not None else None
                v = self.get_const_val(expr.operand)
                if v is not None:
                    if expr.op == "-": return (-v) & 0xFFFF
                    if expr.op == "~": return (~v) & 0xFFFF
                    if expr.op == "!": return 1 if v == 0 else 0
            if isinstance(expr, BinaryOp):
                if self.is_f16_expr(expr.lhs) or self.is_f16_expr(expr.rhs):
                    return None
                if self.is_any_fp4_expr(expr.lhs) or self.is_any_fp4_expr(expr.rhs):
                    return None
                l = self.get_const_val(expr.lhs)
                r = self.get_const_val(expr.rhs)
                if l is not None and r is not None:
                    op = expr.op
                    if op == "+": return (l + r) & 0xFFFF
                    if op == "-": return (l - r) & 0xFFFF
                    if op == "*": return (l * r) & 0xFFFF
                    if op == "/" and r != 0: return (l // r) & 0xFFFF
                    if op == "%" and r != 0: return (l % r) & 0xFFFF
                    if op == "&": return (l & r) & 0xFFFF
                    if op == "|": return (l | r) & 0xFFFF
                    if op == "^": return (l ^ r) & 0xFFFF
                    if op == "<<": return 0 if r >= 16 else ((l << r) & 0xFFFF)
                    if op == ">>": return 0 if r >= 16 else ((l >> r) & 0xFFFF)
                    if op == "==": return 1 if l == r else 0
                    if op == "!=": return 1 if l != r else 0
                    if op == "<":  return 1 if l < r else 0
                    if op == ">":  return 1 if l > r else 0
                    if op == "<=": return 1 if l <= r else 0
                    if op == ">=": return 1 if l >= r else 0
                    if op == "&&": return 1 if (l != 0 and r != 0) else 0
                    if op == "||": return 1 if (l != 0 or r != 0) else 0
        return None

    def is_local_var(self, name: str) -> bool:
        if self.current_func:
            for pname, _ in self.current_func.params:
                if pname == name:
                    return True
            for decl in self.current_func.locals_decls:
                if decl.name == name:
                    return True
        return False

    def is_simple_expr(self, expr: Expr) -> bool:
        return isinstance(expr, (IntLit, FloatLit, Fp4Lit, StrLit, VarRef)) or self.get_const_val(expr) is not None

    def expr_contains_call(self, node: Any) -> bool:
        if node is None:
            return False
        if isinstance(node, (CallExpr, RecvExpr, SpawnExpr, Fp4CtorExpr)):
            return True
        if isinstance(node, BinaryOp) and (
            self.is_f16_expr(node.lhs) or self.is_f16_expr(node.rhs)
            or self.is_any_fp4_expr(node.lhs) or self.is_any_fp4_expr(node.rhs)
        ):
            return True
        if isinstance(node, UnaryOp) and node.op == "-" and self.is_f16_expr(node.operand):
            return True
        if isinstance(node, list):
            return any(self.expr_contains_call(x) for x in node)
        if isinstance(node, ASTNode):
            return any(
                self.expr_contains_call(v)
                for v in vars(node).values()
                if isinstance(v, (ASTNode, list))
            )
        return False

    def gen_simple_into_reg(self, expr: Expr, reg: str):
        """Evaluate a simple expression into `reg` (R1/R2/R3), touching only R0 and `reg`."""
        cval = self.get_const_val(expr)
        if cval is not None:
            self.emit_load_const(reg, cval)
            return
        if isinstance(expr, StrLit):
            self.emit(f"LOAD16  {reg}, {expr.label}")
            return
        if isinstance(expr, VarRef):
            if not self.is_local_var(expr.name) and expr.name not in self.global_vars and expr.name in self.functions:
                self.emit(f"LOAD16  {reg}, _{expr.name}")
                return
            lbl = self.resolve_var_label(expr.name)
            is_array = self.is_array_expr(expr)
            addr = self.resolve_fixed_address(expr.name)
            if addr is not None:
                if is_array:
                    self.emit_load_const(reg, addr)
                else:
                    self.emit_load_const("R0", addr)
                    self.emit(f"LD      {reg}, (R0)")
            elif is_array:
                self.emit(f"LOAD16  {reg}, {lbl}")
            else:
                self.emit(f"LOAD16  R0, {lbl}")
                self.emit(f"LD      {reg}, (R0)")
            return
        raise CompilerError(f"gen_simple_into_reg called on non-simple expr: {expr}")

    def emit_ret(self):
        self.emit("LOAD16  R0, _ACT4_RET")
        self.emit("JMP     R0")

    def gen_function(self, fn: FunctionDef):
        self.current_func = fn
        saved_asm = self.asm
        fn_asm: List[str] = []
        self.asm = fn_asm
        self.emit_raw(f"; --- Function: {fn.name} ---")
        if fn.trap_vector is not None:
            self.emit_raw(f"; Bound to hardware Trap Vector {fn.trap_vector} (0x{0x0100 + fn.trap_vector * 16:04X})")
        self.emit_raw(f"_{fn.name}:")
        if fn.trap_vector is not None:
            # Return PC was already pushed onto RSP by _trap_N_slot
            self.emit("RPUSH   R1")
            self.emit("RPUSH   R2")
            self.emit("RPUSH   R3")
        else:
            self.emit("RPUSH   R0")
            if fn.name == "main":
                self.emit("LOAD16  R0, _act4_zero_bss")
                self.emit("LINK    R0, R0")
                if self.hw_math:
                    self.emit("LOAD16  R0, _act4_require_hw_math")
                    self.emit("LINK    R0, R0")
                if self.hw_fpu:
                    self.emit("LOAD16  R0, _act4_require_hw_fpu")
                    self.emit("LINK    R0, R0")
                if self.hw_fp4:
                    self.emit("LOAD16  R0, _act4_require_hw_fp4")
                    self.emit("LINK    R0, R0")

        for decl in fn.locals_decls:
            if decl.init_expr is not None and not decl.typ.array_size:
                self.gen_expr(decl.init_expr)
                self.emit(f"LOAD16  R0, _{fn.name}_{decl.name}")
                self.emit("LD      (R0), R1")

        for stmt in fn.body:
            self.gen_stmt(stmt)

        if fn.trap_vector is not None:
            self.emit_raw(f"_{fn.name}_iret:")
            self.emit("RPOP    R3")
            self.emit("RPOP    R2")
            self.emit("RPOP    R1")
            self.emit("RRET")
        else:
            self.emit_ret()

        if self.optimize:
            is_void_fn = (
                fn.name != "main"
                and fn.ret_type.base_type == "void"
                and not fn.ret_type.is_pointer
                and not fn.ret_type.is_func_ptr
            )
            opt = AssemblyOptimizer(
                self.safe_cache_syms,
                fn_name=fn.name,
                is_trap_fn=(fn.trap_vector is not None),
                is_void_fn=is_void_fn,
            )
            fn_asm = opt.optimize(fn_asm)
        self.asm = saved_asm
        self.asm.extend(fn_asm)
        self.emit_raw("")

        for decl in fn.locals_decls:
            if decl.address is not None:
                continue
            lbl = f"_{fn.name}_{decl.name}"
            sz = decl.typ.word_size(self.structs)
            self.bss_entries.append((lbl, sz))

        for pname, ptype in fn.params:
            self.bss_entries.append((f"_{fn.name}_{pname}", 1))
        self.emit_raw("")

        self.current_func = None

    def gen_stmt(self, stmt: ASTNode):
        if isinstance(stmt, CommentNode):
            text = stmt.text
            if text.startswith("//"):
                text = text[2:].strip()
            self.emit_raw(f"; // {text}")

        elif isinstance(stmt, AsmBlock):
            if self.optimize:
                self.emit_raw(AssemblyOptimizer.INLINE_BEGIN)
            self.emit_raw(f"    ; --- Inline Assembly ---")
            for line in stmt.asm_text.splitlines():
                self.emit_raw(f"    {line.strip()}")
            if self.optimize:
                self.emit_raw(AssemblyOptimizer.INLINE_END)

        elif isinstance(stmt, ReturnStmt):
            if stmt.expr is not None:
                self.gen_expr(stmt.expr)
            if self.current_func and self.current_func.trap_vector is not None:
                self.emit(f"LOAD16  R0, _{self.current_func.name}_iret")
                self.emit("JMP     R0")
            else:
                self.emit_ret()

        elif isinstance(stmt, BreakStmt):
            if not self.loop_stack:
                raise CompilerError("break statement outside of loop or switch")
            lbl_break, _ = self.loop_stack[-1]
            self.emit(f"LOAD16  R0, {lbl_break}")
            self.emit(f"JMP     R0")

        elif isinstance(stmt, ContinueStmt):
            if not self.loop_stack:
                raise CompilerError("continue statement outside of loop or switch")
            _, lbl_cont = self.loop_stack[-1]
            self.emit(f"LOAD16  R0, {lbl_cont}")
            self.emit(f"JMP     R0")

        elif isinstance(stmt, IfStmt):
            lbl_else = self.new_label("else")
            lbl_end = self.new_label("endif")
            self.gen_cond_branch(stmt.cond, invert=True, target_label=lbl_else if stmt.else_block else lbl_end)
            for s in stmt.then_block:
                self.gen_stmt(s)
            if stmt.else_block:
                self.emit(f"LOAD16  R0, {lbl_end}")
                self.emit(f"JMP     R0")
                self.emit_raw(f"{lbl_else}:")
                for s in stmt.else_block:
                    self.gen_stmt(s)
                self.emit_raw(f"{lbl_end}:")
            else:
                self.emit_raw(f"{lbl_end}:")

        elif isinstance(stmt, WhileStmt):
            lbl_loop = self.new_label("while_start")
            lbl_exit = self.new_label("while_exit")
            self.loop_stack.append((lbl_exit, lbl_loop))
            self.emit_raw(f"{lbl_loop}:")
            self.gen_cond_branch(stmt.cond, invert=True, target_label=lbl_exit)
            for s in stmt.body:
                self.gen_stmt(s)
            self.emit(f"LOAD16  R0, {lbl_loop}")
            self.emit(f"JMP     R0")
            self.emit_raw(f"{lbl_exit}:")
            self.loop_stack.pop()

        elif isinstance(stmt, ForStmt):
            if stmt.init is not None:
                self.gen_stmt(stmt.init)
            lbl_cond = self.new_label("for_cond")
            lbl_step = self.new_label("for_step")
            lbl_exit = self.new_label("for_exit")
            self.loop_stack.append((lbl_exit, lbl_step))
            self.emit_raw(f"{lbl_cond}:")
            if stmt.cond is not None:
                self.gen_cond_branch(stmt.cond, invert=True, target_label=lbl_exit)
            for s in stmt.body:
                self.gen_stmt(s)
            self.emit_raw(f"{lbl_step}:")
            if stmt.step is not None:
                self.gen_stmt(stmt.step)
            self.emit(f"LOAD16  R0, {lbl_cond}")
            self.emit(f"JMP     R0")
            self.emit_raw(f"{lbl_exit}:")
            self.loop_stack.pop()

        elif isinstance(stmt, SwitchStmt):
            self.gen_switch(stmt)

        elif isinstance(stmt, IncDecStmt):
            self.gen_inc_dec(stmt)

        elif isinstance(stmt, AssignStmt):
            self.gen_assign(stmt)

        elif isinstance(stmt, CallStmt):
            self.gen_expr(stmt.call_expr)

        elif isinstance(stmt, SetByteStmt):
            self.gen_setbyte(stmt)

        elif isinstance(stmt, TrapStmt):
            self.gen_trap_stmt(stmt)

        elif isinstance(stmt, SendStmt):
            self.gen_send(stmt.ch_expr, stmt.val_expr)

        elif isinstance(stmt, SelectStmt):
            self.gen_select(stmt)

    def gen_send(self, ch_expr: Expr, val_expr: Expr):
        if self.is_simple_expr(val_expr):
            self.gen_expr(ch_expr)
            self.gen_simple_into_reg(val_expr, "R2")
        else:
            self.gen_expr(ch_expr)
            self.emit("RCALL   _ACT4_APUSH_R1")
            self.gen_expr(val_expr)
            self.emit("LD      R2, R1")
            self.emit("RCALL   _ACT4_APOP_R1")
        self.uses_csp_send = True
        self.emit("RCALL   _ACT4_CSP_SEND")

    def gen_select(self, stmt: SelectStmt):
        lbl_poll = self.new_label("select_poll")
        lbl_done = self.new_label("select_done")
        self.emit_raw(f"{lbl_poll}:")
        for case in stmt.cases:
            lbl_next = self.new_label("select_next")
            if case.kind == "recv":
                self.gen_expr(case.ch_expr)
                self.uses_csp_try_recv = True
                self.emit("RCALL   _ACT4_CSP_TRY_RECV")
                self.emit(f"LOAD16  R0, {lbl_next}")
                self.emit("JMP.Z   R0, R2")
                if case.target_lval is not None:
                    if isinstance(case.target_lval, VarRef):
                        self.gen_lvalue_addr(case.target_lval)
                        self.emit("LD      (R0), R1")
                    else:
                        self.emit("RCALL   _ACT4_APUSH_R1")
                        self.gen_lvalue_addr(case.target_lval)
                        self.emit("LD      R2, R0")
                        self.emit("RCALL   _ACT4_APOP_R1")
                        self.emit("LD      (R2), R1")
                for s in case.body:
                    self.gen_stmt(s)
                self.emit(f"LOAD16  R0, {lbl_done}")
                self.emit("JMP     R0")
                self.emit_raw(f"{lbl_next}:")
            elif case.kind == "send":
                self.emit("LOAD16  R0, 0x0023")       # NOC_STAT
                self.emit("LD      R2, (R0)")
                self.emit("LD      R0, 4")            # bit 2 = tx_ready
                self.emit("AND     R2, R0")
                self.emit(f"LOAD16  R0, {lbl_next}")
                self.emit("JMP.Z   R0, R2")
                assert case.val_expr is not None
                self.gen_send(case.ch_expr, case.val_expr)
                for s in case.body:
                    self.gen_stmt(s)
                self.emit(f"LOAD16  R0, {lbl_done}")
                self.emit("JMP     R0")
                self.emit_raw(f"{lbl_next}:")
        if stmt.default_body is not None:
            for s in stmt.default_body:
                self.gen_stmt(s)
        else:
            self.emit(f"LOAD16  R0, {lbl_poll}")
            self.emit("JMP     R0")
        self.emit_raw(f"{lbl_done}:")

    def gen_trap_stmt(self, stmt: TrapStmt):
        self.gen_expr(stmt.vector_expr)
        self.emit(f"TRAP    R1, 0x{stmt.data_byte:02X}")

    def gen_switch(self, stmt: SwitchStmt):
        depth = self.switch_depth
        self.switch_depth += 1
        if self.switch_depth > self.max_switch_depth:
            self.max_switch_depth = self.switch_depth
        sw_sym = f"_act4_sw_{depth}"
        self.gen_expr(stmt.expr)
        self.emit(f"LOAD16  R0, {sw_sym}")
        self.emit("LD      (R0), R1")
        lbl_exit = self.new_label("sw_exit")
        n_arms = len(stmt.arms)
        arm_checks = [self.new_label("sw_chk") for _ in range(n_arms)]
        arm_bodies = [self.new_label("sw_arm") for _ in range(n_arms)]
        for i, arm in enumerate(stmt.arms):
            self.emit_raw(f"{arm_checks[i]}:")
            if arm.values is not None:
                next_check = arm_checks[i + 1] if (i + 1) < n_arms else lbl_exit
                for k in arm.values:
                    self.emit(f"LOAD16  R0, {sw_sym}")
                    self.emit("LD      R1, (R0)")
                    self.emit_load_const("R2", k)
                    self.emit("SUB     R1, R2")
                    self.emit(f"LOAD16  R0, {arm_bodies[i]}")
                    self.emit("JMP.Z   R0, R1")
                self.emit(f"LOAD16  R0, {next_check}")
                self.emit("JMP     R0")
            self.emit_raw(f"{arm_bodies[i]}:")
            # No implicit fallthrough: end of arm jumps to lbl_exit; `break` -> lbl_exit;
            # `continue` explicitly falls through into the next arm's body!
            next_body = arm_bodies[i + 1] if (i + 1) < n_arms else lbl_exit
            self.loop_stack.append((lbl_exit, next_body))
            for s in arm.body:
                self.gen_stmt(s)
            self.loop_stack.pop()
            self.emit(f"LOAD16  R0, {lbl_exit}")
            self.emit("JMP     R0")
        self.emit_raw(f"{lbl_exit}:")
        self.switch_depth -= 1

    def _check_const_target(self, target: Expr):
        cur = target
        while isinstance(cur, (IndexAccess, MemberAccess)):
            if isinstance(cur, MemberAccess) and cur.is_arrow:
                return
            cur = cur.target
        if isinstance(cur, VarRef) and not self.is_local_var(cur.name):
            if cur.name in self.constants:
                raise CompilerError(f"Cannot modify const '{cur.name}'")
            g = self.global_vars.get(cur.name)
            if g is not None and g.is_const:
                raise CompilerError(f"Cannot modify const '{cur.name}'")

    def gen_inc_dec(self, stmt: IncDecStmt):
        self._check_const_target(stmt.target)
        self.gen_lvalue_addr(stmt.target)
        self.emit("LD      R1, (R0)")
        if stmt.op == "++":
            self.emit("INC     R1")
        else:
            self.emit("DEC     R1")
        self.emit("LD      (R0), R1")

    def gen_assign(self, stmt: AssignStmt):
        self._check_const_target(stmt.target)
        if stmt.op == "=":
            if isinstance(stmt.target, VarRef):
                self.gen_expr(stmt.value)
                self.gen_lvalue_addr(stmt.target)
                self.emit("LD      (R0), R1")
            elif self.get_const_val(stmt.value) is not None or isinstance(stmt.value, StrLit):
                self.gen_lvalue_addr(stmt.target)
                self.gen_simple_into_reg(stmt.value, "R1")
                self.emit("LD      (R0), R1")
            elif self.is_simple_expr(stmt.value):
                self.gen_lvalue_addr(stmt.target)
                self.emit("LD      R2, R0")
                self.gen_simple_into_reg(stmt.value, "R1")
                self.emit("LD      (R2), R1")
            else:
                self.gen_expr(stmt.value)
                self.emit("RCALL   _ACT4_APUSH_R1")
                self.gen_lvalue_addr(stmt.target)
                self.emit("LD      R2, R0")
                self.emit("RCALL   _ACT4_APOP_R1")
                self.emit("LD      (R2), R1")
        else:
            self.gen_lvalue_addr(stmt.target)
            self.emit("APUSH   R0")
            self.emit("LD      R1, (R0)")
            if self.is_simple_expr(stmt.value):
                self.gen_simple_into_reg(stmt.value, "R2")
            else:
                self.emit("RCALL   _ACT4_APUSH_R1")
                self.gen_expr(stmt.value)
                self.emit("LD      R2, R1")
                self.emit("RCALL   _ACT4_APOP_R1")

            base_op = stmt.op[:-1]
            if self.is_f16_expr(stmt.target) and base_op in ("+", "-", "*", "/"):
                fpu_map = {"+": "ADD", "-": "SUB", "*": "MUL", "/": "DIV"}
                self.emit_fpu_op(fpu_map[base_op])
            elif self.is_any_fp4_expr(stmt.target) and base_op in ("+", "-", "*"):
                fp4_map = {"+": "ADD", "-": "SUB", "*": "MUL"}
                self.emit_fp4_op(fp4_map[base_op])
            elif base_op == "+":
                self.emit("ADD     R1, R2")
            elif base_op == "-":
                self.emit("SUB     R1, R2")
            elif base_op == "&":
                self.emit("AND     R1, R2")
            elif base_op == "|":
                self.emit("OR      R1, R2")
            elif base_op == "^":
                self.emit("XOR     R1, R2")
            elif base_op == "*":
                if self.hw_math:
                    self.emit("RCALL   _ACT4_HW_MUL")
                else:
                    self.emit("RCALL   _ACT4_APUSH_R1")
                    self.emit("APUSH   R2")
                    self.emit("RCALL   MULT")
                    self.emit("RCALL   _ACT4_APOP_R1")
            elif base_op == "/":
                if self.hw_math:
                    self.emit("RCALL   _ACT4_HW_DIV")
                else:
                    self.emit("RCALL   _ACT4_APUSH_R1")
                    self.emit("APUSH   R2")
                    self.emit("RCALL   DIV")
                    self.emit("RCALL   _ACT4_APOP_R1")
            elif base_op == "%":
                if self.hw_math:
                    self.emit("RCALL   _ACT4_HW_MOD")
                else:
                    self.emit("RCALL   _ACT4_APUSH_R1")
                    self.emit("APUSH   R2")
                    self.emit("RCALL   MOD")
                    self.emit("RCALL   _ACT4_APOP_R1")
            elif base_op == "<<":
                if self.hw_math:
                    self.emit("RCALL   _ACT4_HW_SHL")
                else:
                    lbl_lp = self.new_label("shla_loop")
                    lbl_end = self.new_label("shla_done")
                    self.emit_raw(f"{lbl_lp}:")
                    self.emit(f"LOAD16  R0, {lbl_end}")
                    self.emit("JMP.Z   R0, R2")
                    self.emit("SHIFT.L R1")
                    self.emit("DEC     R2")
                    self.emit(f"LOAD16  R0, {lbl_lp}")
                    self.emit("JMP     R0")
                    self.emit_raw(f"{lbl_end}:")
            elif base_op == ">>":
                if self.hw_math:
                    self.emit("RCALL   _ACT4_HW_SHR")
                else:
                    lbl_lp = self.new_label("shra_loop")
                    lbl_end = self.new_label("shra_done")
                    self.emit_raw(f"{lbl_lp}:")
                    self.emit(f"LOAD16  R0, {lbl_end}")
                    self.emit("JMP.Z   R0, R2")
                    self.emit("SHIFT.R R1")
                    self.emit("DEC     R2")
                    self.emit(f"LOAD16  R0, {lbl_lp}")
                    self.emit("JMP     R0")
                    self.emit_raw(f"{lbl_end}:")

            self.emit("APOP    R0")
            self.emit("LD      (R0), R1")

    def gen_setbyte(self, stmt: SetByteStmt):
        if self.is_simple_expr(stmt.index_expr) and self.is_simple_expr(stmt.val_expr):
            self.gen_expr(stmt.base_expr)
            self.gen_simple_into_reg(stmt.index_expr, "R2")
            self.gen_simple_into_reg(stmt.val_expr, "R3")
            self.emit("RCALL   _ACT4_SETBYTE")
            return
        self.gen_expr(stmt.base_expr)
        self.emit("RCALL   _ACT4_APUSH_R1")

        self.gen_expr(stmt.index_expr)
        self.emit("RCALL   _ACT4_APUSH_R1")

        self.gen_expr(stmt.val_expr)
        self.emit("LD      R3, R1")

        self.emit("RCALL   _ACT4_APOP_R2")
        self.emit("RCALL   _ACT4_APOP_R1")
        self.emit("RCALL   _ACT4_SETBYTE")

    def resolve_var_label(self, name: str) -> str:
        if self.current_func:
            for pname, _ in self.current_func.params:
                if pname == name:
                    return f"_{self.current_func.name}_{pname}"
            for decl in self.current_func.locals_decls:
                if decl.name == name:
                    return f"_{self.current_func.name}_{name}"
        return f"_{name}"

    def resolve_fixed_address(self, name: str) -> Optional[int]:
        if self.current_func:
            for pname, _ in self.current_func.params:
                if pname == name:
                    return None
            for decl in self.current_func.locals_decls:
                if decl.name == name:
                    return decl.address
        if name in self.global_vars:
            return self.global_vars[name].address
        return None

    def infer_type_desc(self, expr: Expr) -> Optional[TypeDesc]:
        if isinstance(expr, FloatLit):
            return TypeDesc("f16")
        if isinstance(expr, Fp4Lit):
            return TypeDesc("fp4x4" if expr.is_vec else "fp4")
        if isinstance(expr, Fp4CtorExpr):
            return TypeDesc("fp4x4" if expr.is_vec else "fp4")
        if isinstance(expr, VarRef):
            if self.current_func:
                for pname, ptype in self.current_func.params:
                    if pname == expr.name:
                        return ptype
                for decl in self.current_func.locals_decls:
                    if decl.name == expr.name:
                        return decl.typ
            if expr.name in self.global_vars:
                return self.global_vars[expr.name].typ
            if expr.name in self.f16_constants:
                return TypeDesc("f16")
            if expr.name in self.fp4_constants:
                return TypeDesc("fp4")
            if expr.name in self.fp4x4_constants:
                return TypeDesc("fp4x4")
            return None
        elif isinstance(expr, IndexAccess):
            td = self.infer_type_desc(expr.target)
            if td is None:
                return None
            if td.array_size is not None:
                return TypeDesc(
                    td.base_type,
                    is_pointer=td.is_pointer,
                    array_size=None,
                    is_func_ptr=td.is_func_ptr,
                    func_params=td.func_params,
                    func_ret=td.func_ret,
                )
            if td.is_pointer:
                return TypeDesc(td.base_type, is_pointer=False, array_size=None)
            return TypeDesc(td.base_type)
        elif isinstance(expr, MemberAccess):
            typ_name = self.infer_type(expr.target)
            if typ_name in self.structs:
                for fname, ftype, _ in self.structs[typ_name].fields:
                    if fname == expr.member:
                        return ftype
            return None
        elif isinstance(expr, UnaryOp):
            if expr.op == "*":
                td = self.infer_type_desc(expr.operand)
                if td is None:
                    return None
                if td.array_size is not None:
                    return TypeDesc(
                        td.base_type,
                        is_pointer=td.is_pointer,
                        array_size=None,
                        is_func_ptr=td.is_func_ptr,
                        func_params=td.func_params,
                        func_ret=td.func_ret,
                    )
                if td.is_pointer:
                    return TypeDesc(td.base_type, is_pointer=False, array_size=None)
                return td
            elif expr.op == "&":
                td = self.infer_type_desc(expr.operand)
                if td is not None:
                    return TypeDesc(td.base_type, is_pointer=True)
                return TypeDesc("u16", is_pointer=True)
        elif isinstance(expr, CallExpr):
            if isinstance(expr.callee, VarRef):
                if expr.callee.name in self.functions:
                    return self.functions[expr.callee.name].ret_type
                if expr.callee.name in FPU_INTRINSICS:
                    return TypeDesc(FPU_INTRINSICS[expr.callee.name][2])
                if expr.callee.name in FP4_INTRINSICS:
                    return TypeDesc(FP4_INTRINSICS[expr.callee.name][2])
                if expr.callee.name in FP8_INTRINSICS:
                    return TypeDesc(FP8_INTRINSICS[expr.callee.name][2])
                if expr.callee.name in BF16_INTRINSICS:
                    return TypeDesc(BF16_INTRINSICS[expr.callee.name][2])
        elif isinstance(expr, BinaryOp):
            if expr.op in ("+", "-"):
                lhs_td = self.infer_type_desc(expr.lhs)
                if lhs_td is not None and (lhs_td.is_pointer or lhs_td.array_size is not None):
                    return TypeDesc(lhs_td.base_type, is_pointer=True)
            if expr.op in ("+", "-", "*", "/"):
                if self.is_f16_expr(expr.lhs) or self.is_f16_expr(expr.rhs):
                    return TypeDesc("f16")
            if expr.op in ("+", "-", "*"):
                if self.is_fp4x4_expr(expr.lhs) or self.is_fp4x4_expr(expr.rhs):
                    return TypeDesc("fp4x4")
                if self.is_fp4_expr(expr.lhs) or self.is_fp4_expr(expr.rhs):
                    return TypeDesc("fp4")
        return None

    def is_f16_expr(self, expr: Expr) -> bool:
        if isinstance(expr, FloatLit):
            return True
        if isinstance(expr, UnaryOp) and expr.op == "-":
            return self.is_f16_expr(expr.operand)
        if isinstance(expr, BinaryOp):
            if expr.op in ("+", "-", "*", "/"):
                return self.is_f16_expr(expr.lhs) or self.is_f16_expr(expr.rhs)
            return False
        td = self.infer_type_desc(expr)
        return td is not None and td.base_type == "f16" and not td.is_pointer and td.array_size is None

    def is_fp4_expr(self, expr: Expr) -> bool:
        if isinstance(expr, Fp4Lit):
            return not expr.is_vec
        if isinstance(expr, Fp4CtorExpr):
            return not expr.is_vec
        if isinstance(expr, UnaryOp) and expr.op == "-":
            return self.is_fp4_expr(expr.operand)
        if isinstance(expr, BinaryOp):
            if expr.op in ("+", "-", "*"):
                return (self.is_fp4_expr(expr.lhs) or self.is_fp4_expr(expr.rhs)) and not (
                    self.is_fp4x4_expr(expr.lhs) or self.is_fp4x4_expr(expr.rhs)
                )
            return False
        td = self.infer_type_desc(expr)
        return td is not None and td.base_type == "fp4" and not td.is_pointer and td.array_size is None

    def is_fp4x4_expr(self, expr: Expr) -> bool:
        if isinstance(expr, Fp4Lit):
            return expr.is_vec
        if isinstance(expr, Fp4CtorExpr):
            return expr.is_vec
        if isinstance(expr, UnaryOp) and expr.op == "-":
            return self.is_fp4x4_expr(expr.operand)
        if isinstance(expr, BinaryOp):
            if expr.op in ("+", "-", "*"):
                return self.is_fp4x4_expr(expr.lhs) or self.is_fp4x4_expr(expr.rhs)
            return False
        td = self.infer_type_desc(expr)
        return td is not None and td.base_type == "fp4x4" and not td.is_pointer and td.array_size is None

    def is_any_fp4_expr(self, expr: Expr) -> bool:
        return self.is_fp4_expr(expr) or self.is_fp4x4_expr(expr)

    def emit_fp4_op(self, op_name: str):
        """Emit an FP4x4 1- or 2-operand op (R1=A, [R2=B] -> R1=result) via --hw-fp4 or fp4_soft.a4."""
        if op_name == "ABS":
            self.emit("LOAD16  R0, 0x7777")
            self.emit("AND     R1, R0")
            return
        if op_name == "NEG":
            self.emit("LOAD16  R0, 0x8888")
            self.emit("XOR     R1, R0")
            return
        if self.hw_fp4:
            self.uses_fp4_ops.add(op_name)
            self.emit(f"RCALL   _ACT4_FP4_{op_name}")
            return
        soft_name = FP4_SOFT_FUNCS[op_name]
        if soft_name not in self.functions:
            raise CompilerError(
                f"fp4/fp4x4 operation '{op_name}' requires --hw-fp4 or importing \"fp4_soft.a4\" (missing {soft_name})"
            )
        fn = self.functions[soft_name]
        if len(fn.params) >= 1:
            self.emit(f"LOAD16  R0, _{soft_name}_{fn.params[0][0]}")
            self.emit("LD      (R0), R1")
        if len(fn.params) >= 2:
            self.emit(f"LOAD16  R0, _{soft_name}_{fn.params[1][0]}")
            self.emit("LD      (R0), R2")
        self.emit(f"RCALL   _{soft_name}")

    def emit_fp4_dot_acc(self, args: List[Expr]):
        """Emit 3-arg fp4x4_dot_acc(a, b, acc) -> R1 (f16) via --hw-fp4 or fp4_soft.a4."""
        self.gen_expr(args[0])
        self.emit("RCALL   _ACT4_APUSH_R1")
        self.gen_expr(args[1])
        self.emit("RCALL   _ACT4_APUSH_R1")
        self.gen_expr(args[2])
        if self.hw_fp4:
            self.uses_fp4_dot_acc = True
            self.emit("RCALL   _ACT4_FP4_DOT_ACC")
            return
        soft_name = FP4_SOFT_FUNCS["DOT_ACC"]
        if soft_name not in self.functions:
            raise CompilerError(
                f"fp4x4_dot_acc requires --hw-fp4 or importing \"fp4_soft.a4\" (missing {soft_name})"
            )
        fn = self.functions[soft_name]
        self.emit(f"LOAD16  R0, _{soft_name}_{fn.params[2][0]}")
        self.emit("LD      (R0), R1")
        self.emit("RCALL   _ACT4_APOP_R1")
        self.emit(f"LOAD16  R0, _{soft_name}_{fn.params[1][0]}")
        self.emit("LD      (R0), R1")
        self.emit("RCALL   _ACT4_APOP_R1")
        self.emit(f"LOAD16  R0, _{soft_name}_{fn.params[0][0]}")
        self.emit("LD      (R0), R1")
        self.emit(f"RCALL   _{soft_name}")

    def emit_fp4_pack4_f16(self, args: List[Expr]):
        """Emit 4-arg fp4x4_pack(f0, f1, f2, f3) -> R1 (fp4x4) via --hw-fp4 or fp4_soft.a4."""
        for i in range(3):
            self.gen_expr(args[i])
            self.emit("RCALL   _ACT4_APUSH_R1")
        self.gen_expr(args[3])
        if self.hw_fp4:
            self.uses_fp4_pack4 = True
            self.emit("RCALL   _ACT4_FP4_PACK4")
            return
        soft_name = FP4_SOFT_FUNCS["PACK_F16"]
        if soft_name not in self.functions:
            raise CompilerError(
                f"fp4x4_pack requires --hw-fp4 or importing \"fp4_soft.a4\" (missing {soft_name})"
            )
        fn = self.functions[soft_name]
        self.emit(f"LOAD16  R0, _{soft_name}_{fn.params[3][0]}")
        self.emit("LD      (R0), R1")
        for idx in (2, 1, 0):
            self.emit("RCALL   _ACT4_APOP_R1")
            self.emit(f"LOAD16  R0, _{soft_name}_{fn.params[idx][0]}")
            self.emit("LD      (R0), R1")
        self.emit(f"RCALL   _{soft_name}")

    def emit_fpu_op(self, op_name: str):
        """Emit an FP16 operation (R1=A, [R2=B] -> R1=result) via --hw-fpu or fp16_soft.a4."""
        if self.hw_fpu:
            self.uses_fpu_ops.add(op_name)
            self.emit(f"RCALL   _ACT4_FPU_{op_name}")
            return
        soft_name = f"fp16_soft_{op_name.lower()}"
        if soft_name not in self.functions:
            raise CompilerError(
                f"f16 operation '{op_name}' requires --hw-fpu or importing \"fp16_soft.a4\" (missing {soft_name})"
            )
        fn = self.functions[soft_name]
        if len(fn.params) >= 1:
            self.emit(f"LOAD16  R0, _{soft_name}_{fn.params[0][0]}")
            self.emit("LD      (R0), R1")
        if len(fn.params) >= 2:
            self.emit(f"LOAD16  R0, _{soft_name}_{fn.params[1][0]}")
            self.emit("LD      (R0), R2")
        self.emit(f"RCALL   _{soft_name}")

    def is_array_expr(self, expr: Expr) -> bool:
        td = self.infer_type_desc(expr)
        return td is not None and td.array_size is not None

    def infer_type(self, expr: Expr) -> str:
        td = self.infer_type_desc(expr)
        return td.base_type if td is not None else "u16"

    def get_member_type_name(self, target: Expr, member: str) -> Optional[str]:
        typ_name = self.infer_type(target)
        if typ_name in self.structs:
            for fname, ftype, _ in self.structs[typ_name].fields:
                if fname == member:
                    if ftype.is_pointer or ftype.is_func_ptr:
                        return None
                    return ftype.base_type
        return None

    def get_member_offset(self, target: Expr, member: str) -> int:
        typ_name = self.infer_type(target)
        if typ_name in self.structs:
            for fname, _, off in self.structs[typ_name].fields:
                if fname == member:
                    return off
        return 0

    def get_index_elem_word_size(self, target: Expr) -> int:
        td = self.infer_type_desc(target)
        if td is not None:
            if td.array_size is not None:
                elem = TypeDesc(
                    td.base_type,
                    is_pointer=td.is_pointer,
                    array_size=None,
                    is_func_ptr=td.is_func_ptr,
                )
                return elem.word_size(self.structs)
            if td.is_pointer:
                elem = TypeDesc(td.base_type, is_pointer=False, array_size=None)
                return elem.word_size(self.structs)
        return 1

    def gen_cond_branch(self, cond: Expr, invert: bool, target_label: str):
        if self.optimize:
            cval = self.get_const_val(cond)
            if cval is not None:
                cond_true = (cval != 0)
                should_branch = (not cond_true) if invert else cond_true
                if should_branch:
                    self.emit(f"LOAD16  R0, {target_label}")
                    self.emit("JMP     R0")
                return

        if isinstance(cond, BinaryOp) and cond.op == "||":
            if invert:
                lbl_true = self.new_label("or_true")
                self.gen_cond_branch(cond.lhs, invert=False, target_label=lbl_true)
                self.gen_cond_branch(cond.rhs, invert=True, target_label=target_label)
                self.emit_raw(f"{lbl_true}:")
            else:
                self.gen_cond_branch(cond.lhs, invert=False, target_label=target_label)
                self.gen_cond_branch(cond.rhs, invert=False, target_label=target_label)
            return

        if isinstance(cond, BinaryOp) and cond.op == "&&":
            if invert:
                self.gen_cond_branch(cond.lhs, invert=True, target_label=target_label)
                self.gen_cond_branch(cond.rhs, invert=True, target_label=target_label)
            else:
                lbl_false = self.new_label("and_false")
                self.gen_cond_branch(cond.lhs, invert=True, target_label=lbl_false)
                self.gen_cond_branch(cond.rhs, invert=False, target_label=target_label)
                self.emit_raw(f"{lbl_false}:")
            return

        if isinstance(cond, BinaryOp) and cond.op in ("==", "!=", "<", ">", "<=", ">="):
            if self.is_f16_expr(cond.lhs) or self.is_f16_expr(cond.rhs):
                if self.is_simple_expr(cond.rhs):
                    self.gen_expr(cond.lhs)
                    self.gen_simple_into_reg(cond.rhs, "R2")
                else:
                    self.gen_expr(cond.lhs)
                    self.emit("RCALL   _ACT4_APUSH_R1")
                    self.gen_expr(cond.rhs)
                    self.emit("LD      R2, R1")
                    self.emit("RCALL   _ACT4_APOP_R1")
                self.emit_fpu_op("CMP")
                mask = {"==": 2, "!=": 2, "<": 1, "<=": 3, ">": 4, ">=": 6}[cond.op]
                self.emit(f"LD      R0, {mask}")
                self.emit("AND     R1, R0")
                branch_on_zero = (cond.op == "!=") ^ invert
                if branch_on_zero:
                    self.emit(f"LOAD16  R0, {target_label}")
                    self.emit("JMP.Z   R0, R1")
                else:
                    lbl_skip = self.new_label("fcmp_skip")
                    self.emit(f"LOAD16  R0, {lbl_skip}")
                    self.emit("JMP.Z   R0, R1")
                    self.emit(f"LOAD16  R0, {target_label}")
                    self.emit("JMP     R0")
                    self.emit_raw(f"{lbl_skip}:")
                return

            op = cond.op
            if invert:
                inv_map = {"==": "!=", "!=": "==", "<": ">=", ">": "<=", "<=": ">", ">=": "<"}
                op = inv_map[op]

            rhs_const = self.get_const_val(cond.rhs)
            lhs_const = self.get_const_val(cond.lhs) if self.optimize else None
            # Unsigned zero-comparison reductions: a <= 0 / a < 1 == (a == 0); a > 0 / a >= 1 == (a != 0)
            if self.optimize and rhs_const is not None:
                if (op == "<=" and rhs_const == 0) or (op == "<" and rhs_const == 1):
                    op = "=="
                    rhs_const = 0
                elif (op == ">" and rhs_const == 0) or (op == ">=" and rhs_const == 1):
                    op = "!="
                    rhs_const = 0
            if op in ("==", "!=") and rhs_const == 0:
                self.gen_expr(cond.lhs)
                if op == "==":
                    self.emit(f"LOAD16  R0, {target_label}")
                    self.emit("JMP.Z   R0, R1")
                else:
                    lbl_skip = self.new_label("eq_skip")
                    self.emit(f"LOAD16  R0, {lbl_skip}")
                    self.emit("JMP.Z   R0, R1")
                    self.emit(f"LOAD16  R0, {target_label}")
                    self.emit("JMP     R0")
                    self.emit_raw(f"{lbl_skip}:")
                return
            if self.optimize and lhs_const == 0 and op in ("==", "!=", "<", ">="):
                # 0 == x -> x == 0; 0 != x -> x != 0; 0 < x -> x != 0; 0 >= x -> x == 0
                self.gen_expr(cond.rhs)
                if op in ("==", ">="):
                    self.emit(f"LOAD16  R0, {target_label}")
                    self.emit("JMP.Z   R0, R1")
                else:
                    lbl_skip = self.new_label("eq_skip")
                    self.emit(f"LOAD16  R0, {lbl_skip}")
                    self.emit("JMP.Z   R0, R1")
                    self.emit(f"LOAD16  R0, {target_label}")
                    self.emit("JMP     R0")
                    self.emit_raw(f"{lbl_skip}:")
                return

            # Optimize relational comparisons to single-level _CMP_LT where possible
            if self.optimize and op in ("<", ">", "<=", ">="):
                if op == ">=":
                    # a >= b  <==>  !(a < b): call _CMP_LT and branch on 0 (saves 2 nested calls + DEC R1!)
                    if self.is_simple_expr(cond.rhs):
                        self.gen_expr(cond.lhs)
                        self.gen_simple_into_reg(cond.rhs, "R2")
                    else:
                        self.gen_expr(cond.lhs)
                        self.emit("RCALL   _ACT4_APUSH_R1")
                        self.gen_expr(cond.rhs)
                        self.emit("LD      R2, R1")
                        self.emit("RCALL   _ACT4_APOP_R1")
                    self.emit("RCALL   _CMP_LT")
                    self.emit(f"LOAD16  R0, {target_label}")
                    self.emit("JMP.Z   R0, R1")
                    return
                if op == "<=" and self.is_simple_expr(cond.lhs) and self.is_simple_expr(cond.rhs):
                    # a <= b  <==>  !(b < a): single-level _CMP_LT + JMP.Z!
                    self.gen_expr(cond.rhs)
                    self.gen_simple_into_reg(cond.lhs, "R2")
                    self.emit("RCALL   _CMP_LT")
                    self.emit(f"LOAD16  R0, {target_label}")
                    self.emit("JMP.Z   R0, R1")
                    return
                if op == ">" and self.is_simple_expr(cond.lhs) and self.is_simple_expr(cond.rhs):
                    # a > b  <==>  b < a: single-level _CMP_LT!
                    self.gen_expr(cond.rhs)
                    self.gen_simple_into_reg(cond.lhs, "R2")
                    self.emit("RCALL   _CMP_LT")
                    self.emit(f"LOAD16  R2, {target_label}")
                    self.emit("DEC     R1")
                    self.emit("JMP.Z   R2, R1")
                    return

            if self.is_simple_expr(cond.rhs):
                self.gen_expr(cond.lhs)
                self.gen_simple_into_reg(cond.rhs, "R2")
            else:
                self.gen_expr(cond.lhs)
                self.emit("RCALL   _ACT4_APUSH_R1")

                self.gen_expr(cond.rhs)
                self.emit("LD      R2, R1")
                self.emit("RCALL   _ACT4_APOP_R1")

            if op == "==":
                self.emit("SUB     R1, R2")
                self.emit(f"LOAD16  R0, {target_label}")
                self.emit(f"JMP.Z   R0, R1")
            elif op == "!=":
                lbl_skip = self.new_label("eq_skip")
                self.emit("SUB     R1, R2")
                self.emit(f"LOAD16  R0, {lbl_skip}")
                self.emit(f"JMP.Z   R0, R1")
                self.emit(f"LOAD16  R0, {target_label}")
                self.emit(f"JMP     R0")
                self.emit_raw(f"{lbl_skip}:")
            elif op == "<":
                self.emit("RCALL   _CMP_LT")
                self.emit(f"LOAD16  R2, {target_label}")
                self.emit("DEC     R1")
                self.emit(f"JMP.Z   R2, R1")
            elif op == ">":
                self.emit("RCALL   _CMP_GT")
                self.emit(f"LOAD16  R2, {target_label}")
                self.emit("DEC     R1")
                self.emit(f"JMP.Z   R2, R1")
            elif op == "<=":
                self.emit("RCALL   _CMP_LE")
                self.emit(f"LOAD16  R2, {target_label}")
                self.emit("DEC     R1")
                self.emit(f"JMP.Z   R2, R1")
            elif op == ">=":
                self.emit("RCALL   _CMP_GE")
                self.emit(f"LOAD16  R2, {target_label}")
                self.emit("DEC     R1")
                self.emit(f"JMP.Z   R2, R1")
        else:
            self.gen_expr(cond)
            if invert:
                self.emit(f"LOAD16  R0, {target_label}")
                self.emit(f"JMP.Z   R0, R1")
            else:
                lbl_skip = self.new_label("skip")
                self.emit(f"LOAD16  R0, {lbl_skip}")
                self.emit(f"JMP.Z   R0, R1")
                self.emit(f"LOAD16  R0, {target_label}")
                self.emit(f"JMP     R0")
                self.emit_raw(f"{lbl_skip}:")

    def gen_lvalue_addr(self, expr: Expr):
        if isinstance(expr, VarRef):
            addr = self.resolve_fixed_address(expr.name)
            if addr is not None:
                self.emit_load_const("R0", addr)
            else:
                lbl = self.resolve_var_label(expr.name)
                self.emit(f"LOAD16  R0, {lbl}")

        elif isinstance(expr, UnaryOp) and expr.op == "*":
            self.gen_expr(expr.operand)  # R1 = pointer address
            self.emit("LD      R0, R1")

        elif isinstance(expr, IndexAccess):
            elem_sz = self.get_index_elem_word_size(expr.target)
            idx_const = self.get_const_val(expr.index)
            if idx_const is not None:
                self.gen_expr(expr.target)
                off = (idx_const * elem_sz) & 0xFFFF
                if off != 0:
                    self.emit_load_const("R2", off)
                    self.emit("ADD     R1, R2")
                self.emit("LD      R0, R1")
            elif self.is_simple_expr(expr.target):
                self.gen_expr(expr.index)
                if elem_sz > 1:
                    if (elem_sz & (elem_sz - 1)) == 0 and elem_sz <= 64:
                        s = elem_sz
                        while s > 1:
                            self.emit("SHIFT.L R1")
                            s >>= 1
                    else:
                        if self.hw_math:
                            self.emit_load_const("R2", elem_sz)
                            self.emit("RCALL   _ACT4_HW_MUL")
                        else:
                            self.emit("RCALL   _ACT4_APUSH_R1")
                            self.emit_load_const("R1", elem_sz)
                            self.emit("RCALL   _ACT4_APUSH_R1")
                            self.emit("RCALL   MULT")
                            self.emit("RCALL   _ACT4_APOP_R1")
                self.gen_simple_into_reg(expr.target, "R2")
                self.emit("ADD     R1, R2")
                self.emit("LD      R0, R1")
            else:
                self.gen_expr(expr.target)
                self.emit("RCALL   _ACT4_APUSH_R1")

                self.gen_expr(expr.index)
                if elem_sz > 1:
                    if (elem_sz & (elem_sz - 1)) == 0 and elem_sz <= 64:
                        s = elem_sz
                        while s > 1:
                            self.emit("SHIFT.L R1")
                            s >>= 1
                    else:
                        if self.hw_math:
                            self.emit_load_const("R2", elem_sz)
                            self.emit("RCALL   _ACT4_HW_MUL")
                        else:
                            self.emit("RCALL   _ACT4_APUSH_R1")
                            self.emit_load_const("R1", elem_sz)
                            self.emit("RCALL   _ACT4_APUSH_R1")
                            self.emit("RCALL   MULT")
                            self.emit("RCALL   _ACT4_APOP_R1")

                self.emit("RCALL   _ACT4_APOP_R2")
                self.emit("ADD     R1, R2")
                self.emit("LD      R0, R1")

        elif isinstance(expr, MemberAccess):
            offset = self.get_member_offset(expr.target, expr.member)
            if expr.is_arrow:
                self.gen_expr(expr.target)
            else:
                self.gen_lvalue_addr(expr.target)
                self.emit("LD      R1, R0")
            if offset != 0:
                self.emit_load_const("R2", offset)
                self.emit("ADD     R1, R2")
            self.emit("LD      R0, R1")
        else:
            raise CompilerError(f"Cannot take address of non-lvalue expression: {expr}")

    def gen_expr(self, expr: Expr):
        if self.optimize:
            cval = self.get_const_val(expr)
            if cval is not None:
                self.emit_load_const("R1", cval)
                return

        if isinstance(expr, IntLit):
            self.emit_load_const("R1", expr.val)

        elif isinstance(expr, FloatLit):
            self.emit_load_const("R1", expr.bits)

        elif isinstance(expr, Fp4Lit):
            self.emit_load_const("R1", expr.bits)

        elif isinstance(expr, Fp4CtorExpr):
            if not expr.is_vec:
                arg = expr.args[0]
                self.gen_expr(arg)
                if self.is_f16_expr(arg):
                    self.emit_fp4_op("F16_TO_FP4")
                else:
                    self.emit("LD      R0, 15")
                    self.emit("AND     R1, R0")
            elif len(expr.args) == 1:
                arg = expr.args[0]
                self.gen_expr(arg)
                if self.is_f16_expr(arg):
                    self.emit_fp4_op("F16_TO_FP4")
                self.uses_fp4_splat = True
                self.emit("RCALL   _ACT4_FP4_SPLAT")
            else:
                if all(self.is_f16_expr(a) for a in expr.args):
                    self.emit_fp4_pack4_f16(expr.args)
                else:
                    for i in range(4):
                        a = expr.args[i]
                        self.gen_expr(a)
                        if self.is_f16_expr(a):
                            self.emit_fp4_op("F16_TO_FP4")
                        if i < 3:
                            self.emit("RCALL   _ACT4_APUSH_R1")
                    self.uses_fp4_pack4_nibs = True
                    self.emit("RCALL   _ACT4_FP4_PACK4_NIBS")

        elif isinstance(expr, StrLit):
            self.emit(f"LOAD16  R1, {expr.label}")

        elif isinstance(expr, VarRef):
            self.gen_simple_into_reg(expr, "R1")

        elif isinstance(expr, UnaryOp):
            if expr.op == "&":
                self.gen_lvalue_addr(expr.operand)
                self.emit("LD      R1, R0")
            elif expr.op == "*":
                self.gen_expr(expr.operand)
                self.emit("LD      R0, R1")
                self.emit("LD      R1, (R0)")
            elif expr.op == "~":
                self.gen_expr(expr.operand)
                self.emit("NOT     R1")
            elif expr.op == "-":
                if isinstance(expr.operand, FloatLit):
                    self.emit_load_const("R1", (expr.operand.bits ^ 0x8000) & 0xFFFF)
                else:
                    self.gen_expr(expr.operand)
                    if self.is_f16_expr(expr.operand):
                        self.emit_fpu_op("NEG")
                    elif self.is_fp4x4_expr(expr.operand):
                        self.emit_fp4_op("NEG")
                    elif self.is_fp4_expr(expr.operand):
                        self.emit("LD      R0, 8")
                        self.emit("XOR     R1, R0")
                        self.emit("LD      R0, 15")
                        self.emit("AND     R1, R0")
                    else:
                        self.emit("LD      R2, R1")
                        self.emit("LD0     R1")
                        self.emit("SUB     R1, R2")
            elif expr.op == "!":
                self.gen_expr(expr.operand)
                lbl_true = self.new_label("not_true")
                lbl_done = self.new_label("not_done")
                self.emit(f"LOAD16  R0, {lbl_true}")
                self.emit(f"JMP.Z   R0, R1")
                self.emit("LD0     R1")
                self.emit(f"LOAD16  R0, {lbl_done}")
                self.emit(f"JMP     R0")
                self.emit_raw(f"{lbl_true}:")
                self.emit("LD0     R1")
                self.emit("INC     R1")
                self.emit_raw(f"{lbl_done}:")

        elif isinstance(expr, BinaryOp):
            self.gen_binary(expr)

        elif isinstance(expr, IndexAccess):
            self.gen_lvalue_addr(expr)
            if self.is_array_expr(expr):
                self.emit("LD      R1, R0")
            else:
                self.emit("LD      R1, (R0)")

        elif isinstance(expr, MemberAccess):
            self.gen_lvalue_addr(expr)
            if self.is_array_expr(expr):
                self.emit("LD      R1, R0")
            else:
                self.emit("LD      R1, (R0)")

        elif isinstance(expr, CallExpr):
            self.gen_call(expr)

        elif isinstance(expr, GetByteExpr):
            if self.is_simple_expr(expr.index_expr):
                self.gen_expr(expr.base_expr)
                self.gen_simple_into_reg(expr.index_expr, "R2")
                self.emit("RCALL   _ACT4_GETBYTE")
            else:
                self.gen_expr(expr.base_expr)
                self.emit("RCALL   _ACT4_APUSH_R1")
                self.gen_expr(expr.index_expr)
                self.emit("LD      R2, R1")
                self.emit("RCALL   _ACT4_APOP_R1")
                self.emit("RCALL   _ACT4_GETBYTE")

        elif isinstance(expr, ChanCtorExpr):
            cval = self.get_const_val(expr.core_expr)
            if cval is not None:
                h = (cval & 0x00FF) | (0x8000 if expr.is_mbox else 0)
                self.emit_load_const("R1", h)
            else:
                self.gen_expr(expr.core_expr)
                self.emit("LOAD16  R2, 0x00FF")
                self.emit("AND     R1, R2")
                if expr.is_mbox:
                    self.emit("LOAD16  R2, 0x8000")
                    self.emit("OR      R1, R2")

        elif isinstance(expr, RecvExpr):
            self.gen_expr(expr.ch_expr)
            self.uses_csp_recv = True
            self.emit("RCALL   _ACT4_CSP_RECV")

        elif isinstance(expr, SpawnExpr):
            if isinstance(expr.arg_expr, VarRef) and expr.arg_expr.name in self.functions:
                if "fiber_spawn" not in self.functions:
                    raise CompilerError(
                        f"spawn({expr.arg_expr.name}) requires importing \"fiber.a4\" (fiber_spawn)"
                    )
                self.gen_call(CallExpr(VarRef("fiber_spawn"), [expr.arg_expr]))
            else:
                self.gen_expr(expr.arg_expr)
                self.uses_csp_spawn = True
                self.emit("RCALL   _ACT4_CSP_SPAWN")

    def gen_binary(self, expr: BinaryOp):
        if expr.op in ("&&", "||"):
            lbl_false = self.new_label("log_false")
            lbl_done = self.new_label("log_done")
            self.gen_cond_branch(expr, invert=True, target_label=lbl_false)
            self.emit("LD0     R1")
            self.emit("INC     R1")
            self.emit(f"LOAD16  R0, {lbl_done}")
            self.emit("JMP     R0")
            self.emit_raw(f"{lbl_false}:")
            self.emit("LD0     R1")
            self.emit_raw(f"{lbl_done}:")
            return

        if self.is_f16_expr(expr.lhs) or self.is_f16_expr(expr.rhs):
            if self.is_simple_expr(expr.rhs):
                self.gen_expr(expr.lhs)
                self.gen_simple_into_reg(expr.rhs, "R2")
            else:
                self.gen_expr(expr.lhs)
                self.emit("RCALL   _ACT4_APUSH_R1")
                self.gen_expr(expr.rhs)
                self.emit("LD      R2, R1")
                self.emit("RCALL   _ACT4_APOP_R1")
            if expr.op in ("+", "-", "*", "/"):
                fpu_map = {"+": "ADD", "-": "SUB", "*": "MUL", "/": "DIV"}
                self.emit_fpu_op(fpu_map[expr.op])
                return
            if expr.op in ("==", "!=", "<", ">", "<=", ">="):
                self.emit_fpu_op("CMP")
                mask = {"==": 2, "!=": 2, "<": 1, "<=": 3, ">": 4, ">=": 6}[expr.op]
                self.emit(f"LD      R0, {mask}")
                self.emit("AND     R1, R0")
                lbl_z = self.new_label("fcmp_z")
                lbl_done = self.new_label("fcmp_done")
                self.emit(f"LOAD16  R0, {lbl_z}")
                self.emit("JMP.Z   R0, R1")
                self.emit("LD0     R1")
                if expr.op != "!=":
                    self.emit("INC     R1")
                self.emit(f"LOAD16  R0, {lbl_done}")
                self.emit("JMP     R0")
                self.emit_raw(f"{lbl_z}:")
                self.emit("LD0     R1")
                if expr.op == "!=":
                    self.emit("INC     R1")
                self.emit_raw(f"{lbl_done}:")
                return
            raise CompilerError(f"Unsupported operator '{expr.op}' on f16 operands")

        if self.is_any_fp4_expr(expr.lhs) or self.is_any_fp4_expr(expr.rhs):
            if expr.op in ("+", "-", "*"):
                if self.is_simple_expr(expr.rhs):
                    self.gen_expr(expr.lhs)
                    self.gen_simple_into_reg(expr.rhs, "R2")
                else:
                    self.gen_expr(expr.lhs)
                    self.emit("RCALL   _ACT4_APUSH_R1")
                    self.gen_expr(expr.rhs)
                    self.emit("LD      R2, R1")
                    self.emit("RCALL   _ACT4_APOP_R1")
                fp4_map = {"+": "ADD", "-": "SUB", "*": "MUL"}
                self.emit_fp4_op(fp4_map[expr.op])
                return
            if expr.op not in ("==", "!=", "&", "|", "^"):
                raise CompilerError(f"Unsupported operator '{expr.op}' on fp4/fp4x4 operands")

        rhs_const = self.get_const_val(expr.rhs)
        lhs_const = self.get_const_val(expr.lhs) if self.optimize else None
        if self.optimize and rhs_const is not None:
            if rhs_const == 0 and expr.op in ("+", "-", "|", "^", "<<", ">>"):
                self.gen_expr(expr.lhs)
                return
            if rhs_const == 1 and expr.op in ("*", "/"):
                self.gen_expr(expr.lhs)
                return
        if self.optimize and lhs_const is not None:
            if lhs_const == 0 and expr.op in ("+", "|", "^"):
                self.gen_expr(expr.rhs)
                return
            if lhs_const == 1 and expr.op == "+":
                self.gen_expr(expr.rhs)
                self.emit("INC     R1")
                return
            if lhs_const == 1 and expr.op == "*":
                self.gen_expr(expr.rhs)
                return
            if expr.op == "*" and lhs_const > 0 and (lhs_const & (lhs_const - 1)) == 0 and lhs_const <= 64:
                self.gen_expr(expr.rhs)
                s = lhs_const
                while s > 1:
                    self.emit("SHIFT.L R1")
                    s >>= 1
                return
        if expr.op == ">>" and rhs_const is not None:
            self.gen_expr(expr.lhs)
            cnt = rhs_const & 0x0F
            if self.hw_math and cnt >= 4:
                self.emit_load_const("R2", cnt)
                self.emit("RCALL   _ACT4_HW_SHR")
            else:
                for _ in range(cnt):
                    self.emit("SHIFT.R R1")
            return
        if expr.op == "<<" and rhs_const is not None:
            self.gen_expr(expr.lhs)
            cnt = rhs_const & 0x0F
            if self.hw_math and cnt >= 4:
                self.emit_load_const("R2", cnt)
                self.emit("RCALL   _ACT4_HW_SHL")
            else:
                for _ in range(cnt):
                    self.emit("SHIFT.L R1")
            return
        if expr.op == "*" and rhs_const is not None and rhs_const > 0 and (rhs_const & (rhs_const - 1)) == 0 and rhs_const <= 64:
            self.gen_expr(expr.lhs)
            s = rhs_const
            while s > 1:
                self.emit("SHIFT.L R1")
                s >>= 1
            return
        if expr.op == "+" and rhs_const == 1:
            self.gen_expr(expr.lhs)
            self.emit("INC     R1")
            return
        if expr.op == "-" and rhs_const == 1:
            self.gen_expr(expr.lhs)
            self.emit("DEC     R1")
            return

        if self.is_simple_expr(expr.rhs):
            self.gen_expr(expr.lhs)
            self.gen_simple_into_reg(expr.rhs, "R2")
        else:
            self.gen_expr(expr.lhs)
            self.emit("RCALL   _ACT4_APUSH_R1")

            self.gen_expr(expr.rhs)
            self.emit("LD      R2, R1")
            self.emit("RCALL   _ACT4_APOP_R1")

        if expr.op == "+":
            self.emit("ADD     R1, R2")
        elif expr.op == "-":
            self.emit("SUB     R1, R2")
        elif expr.op == "&":
            self.emit("AND     R1, R2")
        elif expr.op == "|":
            self.emit("OR      R1, R2")
        elif expr.op == "^":
            self.emit("XOR     R1, R2")
        elif expr.op == "==":
            lbl_true = self.new_label("eq_true")
            lbl_done = self.new_label("eq_done")
            self.emit("SUB     R1, R2")
            self.emit(f"LOAD16  R0, {lbl_true}")
            self.emit("JMP.Z   R0, R1")
            self.emit("LD0     R1")
            self.emit(f"LOAD16  R0, {lbl_done}")
            self.emit("JMP     R0")
            self.emit_raw(f"{lbl_true}:")
            self.emit("LD0     R1")
            self.emit("INC     R1")
            self.emit_raw(f"{lbl_done}:")
        elif expr.op == "!=":
            lbl_false = self.new_label("ne_false")
            lbl_done = self.new_label("ne_done")
            self.emit("SUB     R1, R2")
            self.emit(f"LOAD16  R0, {lbl_false}")
            self.emit("JMP.Z   R0, R1")
            self.emit("LD0     R1")
            self.emit("INC     R1")
            self.emit(f"LOAD16  R0, {lbl_done}")
            self.emit("JMP     R0")
            self.emit_raw(f"{lbl_false}:")
            self.emit("LD0     R1")
            self.emit_raw(f"{lbl_done}:")
        elif expr.op == "<":
            self.emit("RCALL   _CMP_LT")
        elif expr.op == ">":
            self.emit("RCALL   _CMP_GT")
        elif expr.op == "<=":
            self.emit("RCALL   _CMP_LE")
        elif expr.op == ">=":
            self.emit("RCALL   _CMP_GE")
        elif expr.op == "*":
            if self.hw_math:
                self.emit("RCALL   _ACT4_HW_MUL")
            else:
                self.emit("RCALL   _ACT4_APUSH_R1")
                self.emit("APUSH   R2")
                self.emit("RCALL   MULT")
                self.emit("RCALL   _ACT4_APOP_R1")
        elif expr.op == "/":
            if self.hw_math:
                self.emit("RCALL   _ACT4_HW_DIV")
            else:
                self.emit("RCALL   _ACT4_APUSH_R1")
                self.emit("APUSH   R2")
                self.emit("RCALL   DIV")
                self.emit("RCALL   _ACT4_APOP_R1")
        elif expr.op == "%":
            if self.hw_math:
                self.emit("RCALL   _ACT4_HW_MOD")
            else:
                self.emit("RCALL   _ACT4_APUSH_R1")
                self.emit("APUSH   R2")
                self.emit("RCALL   MOD")
                self.emit("RCALL   _ACT4_APOP_R1")
        elif expr.op == ">>":
            if self.hw_math:
                self.emit("RCALL   _ACT4_HW_SHR")
            else:
                lbl_lp = self.new_label("shr_loop")
                lbl_end = self.new_label("shr_done")
                self.emit_raw(f"{lbl_lp}:")
                self.emit(f"LOAD16  R0, {lbl_end}")
                self.emit("JMP.Z   R0, R2")
                self.emit("SHIFT.R R1")
                self.emit("DEC     R2")
                self.emit(f"LOAD16  R0, {lbl_lp}")
                self.emit("JMP     R0")
                self.emit_raw(f"{lbl_end}:")
        elif expr.op == "<<":
            if self.hw_math:
                self.emit("RCALL   _ACT4_HW_SHL")
            else:
                lbl_lp = self.new_label("shl_loop")
                lbl_end = self.new_label("shl_done")
                self.emit_raw(f"{lbl_lp}:")
                self.emit(f"LOAD16  R0, {lbl_end}")
                self.emit("JMP.Z   R0, R2")
                self.emit("SHIFT.L R1")
                self.emit("DEC     R2")
                self.emit(f"LOAD16  R0, {lbl_lp}")
                self.emit("JMP     R0")
                self.emit_raw(f"{lbl_end}:")

    def gen_call(self, call: CallExpr):
        if isinstance(call.callee, VarRef) and call.callee.name not in self.functions and call.callee.name in FPU_INTRINSICS:
            fpu_op, arity, _ = FPU_INTRINSICS[call.callee.name]
            if len(call.args) != arity:
                raise CompilerError(f"Built-in '{call.callee.name}' expects {arity} argument(s), got {len(call.args)}")
            if fpu_op in ("BITS", "FROM_BITS"):
                self.gen_expr(call.args[0])
                return
            if fpu_op == "FLAGS":
                if self.hw_fpu:
                    self.emit("LOAD16  R0, 0x0034")
                    self.emit("LD      R1, (R0)")
                else:
                    self.emit_fpu_op("FLAGS")
                return
            if fpu_op == "CLEAR_FLAGS":
                if self.hw_fpu:
                    self.emit("LOAD16  R0, 0x0034")
                    self.emit("LD0     R1")
                    self.emit("LD      (R0), R1")
                else:
                    self.emit_fpu_op("CLEAR_FLAGS")
                return
            if arity == 1:
                self.gen_expr(call.args[0])
                self.emit_fpu_op(fpu_op)
                return
            if arity == 2:
                if self.is_simple_expr(call.args[1]):
                    self.gen_expr(call.args[0])
                    self.gen_simple_into_reg(call.args[1], "R2")
                else:
                    self.gen_expr(call.args[0])
                    self.emit("RCALL   _ACT4_APUSH_R1")
                    self.gen_expr(call.args[1])
                    self.emit("LD      R2, R1")
                    self.emit("RCALL   _ACT4_APOP_R1")
                self.emit_fpu_op(fpu_op)
                return

        if isinstance(call.callee, VarRef) and call.callee.name not in self.functions and call.callee.name in FP4_INTRINSICS:
            fp4_op, arity, _ = FP4_INTRINSICS[call.callee.name]
            if arity == -1:
                if len(call.args) not in (1, 2):
                    raise CompilerError(f"Built-in '{call.callee.name}' expects 1 or 2 arguments, got {len(call.args)}")
            elif len(call.args) != arity:
                raise CompilerError(f"Built-in '{call.callee.name}' expects {arity} argument(s), got {len(call.args)}")
            if fp4_op in ("BITS", "FROM_BITS"):
                self.gen_expr(call.args[0])
                return
            if fp4_op == "SPLAT":
                self.gen_expr(call.args[0])
                self.uses_fp4_splat = True
                self.emit("RCALL   _ACT4_FP4_SPLAT")
                return
            if fp4_op == "DOT_ACC":
                self.emit_fp4_dot_acc(call.args)
                return
            if fp4_op == "PACK_F16":
                self.emit_fp4_pack4_f16(call.args)
                return
            if fp4_op == "FP4_TO_F16" and len(call.args) == 1:
                self.gen_expr(call.args[0])
                self.emit("LD0     R2")
                self.emit_fp4_op("FP4_TO_F16")
                return
            if arity == 1:
                self.gen_expr(call.args[0])
                self.emit_fp4_op(fp4_op)
                return
            # 2-argument FP4 intrinsics: DOT, MIN, MAX, EXTRACT, FP4_TO_F16(v, lane)
            if self.is_simple_expr(call.args[1]):
                self.gen_expr(call.args[0])
                self.gen_simple_into_reg(call.args[1], "R2")
            else:
                self.gen_expr(call.args[0])
                self.emit("RCALL   _ACT4_APUSH_R1")
                self.gen_expr(call.args[1])
                self.emit("LD      R2, R1")
                self.emit("RCALL   _ACT4_APOP_R1")
            self.emit_fp4_op(fp4_op)
            return

        if isinstance(call.callee, VarRef) and call.callee.name not in self.functions and call.callee.name in FP8_INTRINSICS:
            fp8_cmd, arity, _ = FP8_INTRINSICS[call.callee.name]
            if len(call.args) != arity:
                raise CompilerError(f"Built-in '{call.callee.name}' expects {arity} argument(s), got {len(call.args)}")
            if fp8_cmd == -1:
                self.gen_expr(call.args[0])
                return
            if not self.hw_fp8:
                raise CompilerError(f"Built-in '{call.callee.name}' requires --hw-fp8 (MMIO 0x0050-0x0054, CAP_FP8)")
            if arity == 1:
                self.gen_expr(call.args[0])
                self.emit("LOAD16  R0, 0x0050")
                self.emit("LD      (R0), R1")
            else:
                if self.is_simple_expr(call.args[1]):
                    self.gen_expr(call.args[0])
                    self.gen_simple_into_reg(call.args[1], "R2")
                else:
                    self.gen_expr(call.args[0])
                    self.emit("RCALL   _ACT4_APUSH_R1")
                    self.gen_expr(call.args[1])
                    self.emit("LD      R2, R1")
                    self.emit("RCALL   _ACT4_APOP_R1")
                self.emit("LOAD16  R0, 0x0050")
                self.emit("LD      (R0), R1")
                self.emit("LOAD16  R0, 0x0051")
                self.emit("LD      (R0), R2")
            self.emit("LOAD16  R0, 0x0052")
            self.emit(f"LOAD16  R1, 0x{fp8_cmd:04X}")
            self.emit("LD      (R0), R1")
            self.emit("LOAD16  R0, 0x0053")
            self.emit("LD      R1, (R0)")
            return

        if isinstance(call.callee, VarRef) and call.callee.name not in self.functions and call.callee.name in BF16_INTRINSICS:
            bf16_cmd, arity, _ = BF16_INTRINSICS[call.callee.name]
            if len(call.args) != arity:
                raise CompilerError(f"Built-in '{call.callee.name}' expects {arity} argument(s), got {len(call.args)}")
            if bf16_cmd == -1:
                self.gen_expr(call.args[0])
                return
            if not self.hw_bf16:
                raise CompilerError(f"Built-in '{call.callee.name}' requires --hw-bf16 (MMIO 0x0058-0x005C, CAP_BF16)")
            if bf16_cmd == -2:
                self.emit("LOAD16  R0, 0x005C")
                self.emit("LD      R1, (R0)")
                return
            if bf16_cmd == -3:
                self.emit("LOAD16  R0, 0x005C")
                self.emit("LD0     R1")
                self.emit("LD      (R0), R1")
                return
            if arity == 1:
                self.gen_expr(call.args[0])
                self.emit("LOAD16  R0, 0x0058")
                self.emit("LD      (R0), R1")
            else:
                if self.is_simple_expr(call.args[1]):
                    self.gen_expr(call.args[0])
                    self.gen_simple_into_reg(call.args[1], "R2")
                else:
                    self.gen_expr(call.args[0])
                    self.emit("RCALL   _ACT4_APUSH_R1")
                    self.gen_expr(call.args[1])
                    self.emit("LD      R2, R1")
                    self.emit("RCALL   _ACT4_APOP_R1")
                self.emit("LOAD16  R0, 0x0058")
                self.emit("LD      (R0), R1")
                self.emit("LOAD16  R0, 0x0059")
                self.emit("LD      (R0), R2")
            self.emit("LOAD16  R0, 0x005A")
            self.emit(f"LOAD16  R1, 0x{bf16_cmd:04X}")
            self.emit("LD      (R0), R1")
            self.emit("LOAD16  R0, 0x005B")
            self.emit("LD      R1, (R0)")
            return

        if isinstance(call.callee, VarRef) and call.callee.name in self.functions:
            fn = self.functions[call.callee.name]
            if len(call.args) != len(fn.params):
                raise CompilerError(
                    f"Function '{fn.name}' expects {len(fn.params)} argument(s), got {len(call.args)}"
                )
            cur_name = self.current_func.name if self.current_func else ""
            if len(call.args) == 1:
                pname = fn.params[0][0]
                self.gen_expr(call.args[0])
                self.emit(f"LOAD16  R0, _{fn.name}_{pname}")
                self.emit("LD      (R0), R1")
            elif len(call.args) > 1:
                if fn.name != cur_name and not any(self.expr_contains_call(a) for a in call.args):
                    for idx, arg_expr in enumerate(call.args):
                        pname = fn.params[idx][0]
                        self.gen_expr(arg_expr)
                        self.emit(f"LOAD16  R0, _{fn.name}_{pname}")
                        self.emit("LD      (R0), R1")
                else:
                    for arg_expr in call.args:
                        self.gen_expr(arg_expr)
                        self.emit("RCALL   _ACT4_APUSH_R1")
                    for idx in range(len(call.args) - 1, -1, -1):
                        pname = fn.params[idx][0]
                        self.emit("RCALL   _ACT4_APOP_R1")
                        self.emit(f"LOAD16  R0, _{fn.name}_{pname}")
                        self.emit("LD      (R0), R1")
            self.emit(f"RCALL   _{fn.name}")
        else:
            if len(call.args) == 1:
                self.gen_expr(call.args[0])
                self.emit("LOAD16  R0, _act4_arg0")
                self.emit("LD      (R0), R1")
            elif len(call.args) > 1:
                for arg_expr in call.args:
                    self.gen_expr(arg_expr)
                    self.emit("RCALL   _ACT4_APUSH_R1")
                for idx in range(len(call.args) - 1, -1, -1):
                    self.emit("RCALL   _ACT4_APOP_R1")
                    self.emit(f"LOAD16  R0, _act4_arg{idx}")
                    self.emit("LD      (R0), R1")
            self.gen_expr(call.callee)
            self.emit("LD      R2, R1")
            self.emit("LINK    R2, R0")

# ==============================================================================
# CLI Driver
# ==============================================================================

def main():
    parser = argparse.ArgumentParser(description="ACT4 Compiler for MicroRISC4 Architecture (act4c)")
    parser.add_argument("input", help="ACT4 source file (.a4)")
    parser.add_argument("-o", "--output", default=None, help="Output assembly file (.asm)")
    parser.add_argument("--org", type=lambda x: int(x, 0), default=0x0200,
                        help="Code origin address (default: 0x0200)")
    parser.add_argument("--reloc-to", type=lambda x: int(x, 0), default=None,
                        help="Emit self-relocating stub copying image from --org to runtime address")
    parser.add_argument("--nopreamble", action="store_true",
                        help="Omit startup vector and stack initialization preamble")
    parser.add_argument("--hw-math", action="store_true",
                        help="Lower *, /, %%, and shifts to HW Math Accelerator (0x0010-0x0016) with startup CPU_CAPS guard")
    parser.add_argument("--hw-fpu", action="store_true",
                        help="Lower f16 arithmetic, comparisons, and intrinsics to HW FPU16 Accelerator (0x0030-0x0034) with startup CPU_CAPS.b4 guard")
    parser.add_argument("--hw-fp4", action="store_true",
                        help="Lower fp4/fp4x4 arithmetic, dot-products, and intrinsics to HW FP4x4 Accelerator (0x0038-0x003C) with startup CPU_CAPS.b11 guard")
    parser.add_argument("--hw-fp8", action="store_true",
                        help="Lower fp8/fp8x2 intrinsics to HW FP8x2 Accelerator (0x0050-0x0054, CAP_FP8 / CPU_CAPS.b14)")
    parser.add_argument("--hw-bf16", action="store_true",
                        help="Lower bf16 intrinsics to HW BF16 Accelerator (0x0058-0x005C, CAP_BF16 / CPU_CAPS.b15)")
    parser.add_argument("-O0", "--no-opt", dest="no_opt", action="store_true",
                        help="Disable optimizing backend (register tracking, value numbering & peephole passes)")
    parser.add_argument("-I", "-i", "--include", action="append", default=[],
                        help="Add directory to import search path")
    parser.add_argument("-D", "--define", action="append", default=[],
                        help="Define compile-time u16 constant NAME or NAME=VALUE (for import[COND] and code)")
    parser.add_argument("--size-report", action="store_true",
                        help="Print function/global/BSS size and DCE pruning report to stderr")
    args = parser.parse_args()

    if not os.path.exists(args.input):
        print(f"error: Source file not found: {args.input}", file=sys.stderr)
        sys.exit(1)

    with open(args.input, "r", encoding="utf-8") as f:
        src = f.read()

    tokens = tokenize(src, args.input)

    structs: Dict[str, StructDef] = {}
    constants: Dict[str, int] = {}
    for def_spec in args.define:
        if "=" in def_spec:
            dname, dval_str = def_spec.split("=", 1)
            try:
                dval = int(dval_str.strip(), 0) & 0xFFFF
            except ValueError:
                print(f"error: Invalid -D constant value: '{def_spec}'", file=sys.stderr)
                sys.exit(1)
        else:
            dname, dval = def_spec, 1
        dname = dname.strip()
        if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", dname):
            print(f"error: Invalid -D constant name: '{def_spec}'", file=sys.stderr)
            sys.exit(1)
        constants[dname] = dval
    type_aliases: Dict[str, TypeDesc] = {}
    f16_constants: set = set()
    fp4_constants: set = set()
    fp4x4_constants: set = set()
    parser_obj = Parser(tokens, structs, constants, f16_constants=f16_constants,
                        fp4_constants=fp4_constants, fp4x4_constants=fp4x4_constants,
                        type_aliases=type_aliases)

    def canonical_file(filepath: str) -> str:
        return os.path.normcase(os.path.realpath(os.path.abspath(filepath)))

    imported_files = {canonical_file(args.input)}
    search_dirs = [os.path.dirname(os.path.abspath(args.input))] + list(args.include)

    def resolve_import(rel_name: str, base_file: str) -> str:
        local_candidate = os.path.join(os.path.dirname(os.path.abspath(base_file)), rel_name)
        if os.path.exists(local_candidate):
            return canonical_file(local_candidate)
        for d in search_dirs:
            cand = os.path.join(d, rel_name)
            if os.path.exists(cand):
                return canonical_file(cand)
        raise CompilerError(f"Imported file not found: '{rel_name}'", filename=base_file, line=1)

    def handle_import(rel_name: str, base_file: str) -> List[ASTNode]:
        imp_abs = resolve_import(rel_name, base_file)
        if imp_abs in imported_files:
            return []
        imported_files.add(imp_abs)
        return parse_file_with_imports(imp_abs)

    def parse_file_with_imports(filepath: str) -> List[ASTNode]:
        with open(filepath, "r", encoding="utf-8") as fh:
            fsrc = fh.read()
        ftoks = tokenize(fsrc, filepath)
        fparser = Parser(ftoks, structs, constants, str_dedup=parser_obj.str_dedup,
                         f16_constants=f16_constants, fp4_constants=fp4_constants,
                         fp4x4_constants=fp4x4_constants, type_aliases=type_aliases,
                         import_cb=handle_import, filepath=filepath)
        fparser.string_literals = parser_obj.string_literals
        out_nodes = fparser.parse_program()
        return out_nodes

    try:
        ast = parse_file_with_imports(canonical_file(args.input))
    except CompilerError as e:
        print(e, file=sys.stderr)
        sys.exit(1)

    codegen = CodeGen(ast, structs, constants, parser_obj.string_literals,
                      org=args.org, no_preamble=args.nopreamble, hw_math=args.hw_math,
                      hw_fpu=args.hw_fpu, hw_fp4=args.hw_fp4,
                      hw_fp8=args.hw_fp8, hw_bf16=args.hw_bf16, optimize=not args.no_opt,
                      f16_constants=f16_constants, fp4_constants=fp4_constants,
                      fp4x4_constants=fp4x4_constants, include_dirs=search_dirs,
                      reloc_to=args.reloc_to)
    asm_output = codegen.generate()

    out_file = args.output
    if not out_file:
        base, _ = os.path.splitext(args.input)
        out_file = base + ".asm"

    with open(out_file, "w", encoding="utf-8") as f:
        f.write(asm_output)

    if args.size_report:
        print(codegen.format_size_report(), file=sys.stderr)
    print(f"Successfully compiled '{args.input}' -> '{out_file}'")

if __name__ == "__main__":
    main()

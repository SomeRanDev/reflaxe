// =======================================================
// * RemovePureExpressions
// =======================================================

package reflaxe.preprocessors.implementations;

#if (macro || reflaxe_runtime)
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypedExprTools;

using reflaxe.helpers.NullableMetaAccessHelper;
using reflaxe.helpers.PositionHelper;
using reflaxe.helpers.TVarHelper;
using reflaxe.helpers.TypedExprHelper;
using reflaxe.helpers.TypeHelper;
using reflaxe.helpers.NullHelper;
using Lambda;

/**
	Helper type, this way we don't have to pass the original TSwitch texpr,
	skipping the need to re-capture the parameters.
**/
typedef TSwitchCase = {
	values: Array<TypedExpr>,
	expr: TypedExpr,
}

/**
	Represents the purity level of a class, field, or expression.
**/
enum Purity {
	Pure;
	Impure;
	MaybePure;
	InferredPure;
	ExpectPure(pos: Position);
}

/**
	Walks the expression tree and removes pure (side-effect-free)
	expressions from blocks that are not used as values.
**/
class RemovePureExpressionsImpl {
	/**
		Entry point. Processes the unwrapped block elements of a function body.
	**/
	public static function process(list: Array<TypedExpr>): Array<TypedExpr> {
		final processed = [for(e in list) processRecursive(e)];
		final result = OptimizerTexpr.blockElement([], processed);
		result.reverse();
		return result;
	}

	/**
		Recursively walks the expression tree. At each `TBlock`,
		removes pure expressions from its element list via `blockElement`.
	**/
	static function processRecursive(expr: TypedExpr): TypedExpr {
		final mapped = haxe.macro.TypedExprTools.map(expr, processRecursive);
		return switch(mapped.expr) {
			case TBlock(el): {
				final result = OptimizerTexpr.blockElement([], el);
				result.reverse();
				mapped.copy(TBlock(result));
			}
			case _: {
				mapped;
			}
		};
	}
}

/**
	Provides purity detection forfields, classes, and field accesses
	based on `@:pure` metadata annotations.
**/
@:allow(RemovePureExpressionsImpl)
private class PurityState {
	public static function getPurityFromMeta(mt: MetadataEntry): Purity {
		if(mt == null) {
			return MaybePure;
		}

		final params = mt.params;
		if(params == null || params.length == 0) {
			return MaybePure;
		}

		return switch(params[0].expr) {
			case EConst(CIdent(ident)): {
				switch(ident) {
					case "true" | "inferredPure": Pure;
					case "false": Impure;
					case "expect": ExpectPure(mt.pos);
					case _: MaybePure;
				}
			}
			case _: MaybePure;
		}
	}

	public static function isPure(purity: Purity): Bool {
		return switch(purity) {
			case Pure | InferredPure: true;
			case ExpectPure(_): true;
			case Impure | MaybePure: false;
		}
	}

	static function getFirstPureMetadata(meta: MetaAccess): MetadataEntry {
		return meta.extract(":pure")[0];
	}

	public static function getPurity(c: ClassType, cf: ClassField): Purity {
		final cPurity = getPurityFromMeta(getFirstPureMetadata(c.meta));
		if(isPure(cPurity)) {
			return cPurity;
		}

		final cfPurity = getPurityFromMeta(getFirstPureMetadata(cf.meta));
		return cfPurity;
	}

	public static function isPureFieldAccess(fa: FieldAccess): Bool {
		return switch(fa) {
			case FInstance(c, _, cf) | FStatic(c, cf): {
				isPure(getPurity(c.get(), cf.get()));
			}
			case FAnon(cf) | FClosure(null, cf): {
				isPure(getPurityFromMeta(getFirstPureMetadata(cf.get().meta)));
			}
			case FClosure(c, cf): {
				isPure(getPurity(c.c.get(), cf.get()));
			}
			case FEnum(_, _): true;
			case FDynamic(_): false;
		}
	}
}

@:allow(OptimizerTexpr)
private class ExitLoopException {
	public function new() {}
}

/**
	Core optimization logic ported from the Haxe compiler's `optimizerTexpr.ml`
	and `analyzerTexpr.ml`. Provides side-effect detection and block-level
	pure expression removal.
**/
@:allow(RemovePureExpressionsImpl)
private class OptimizerTexpr {
	/**
		Returns `true` if the expression has observable side effects
		(e.g. function calls, assignments, increments, throws).
		Pure field calls and constructors annotated with `@:pure`
		are not considered side-effecting.
	**/
	public static function hasSideEffects(expr: TypedExpr): Bool {
		switch(expr.expr) {
			case TConst(_), TLocal(_), TTypeExpr(_), TFunction(_), TIdent(_): {
				return false;
			}
			case TCall({expr: TField(e1, fa)}, el) if(PurityState.isPureFieldAccess(fa)): {
				if(hasSideEffects(e1)) {
					return true;
				}
				for(arg in el) {
					if(hasSideEffects(arg)) {
						return true;
					}
				}
				return false;
			}
			case TNew(c, _, el) if(
				c.get().constructor?.get() != null &&
				PurityState.isPure(PurityState.getPurity(c.get(), c.get().constructor.trustMe().get()))
			): {
				for(arg in el) {
					if(hasSideEffects(arg)) {
						return true;
					}
				}
				return false;
			}
			case TField(_, fa) if(!PurityState.isPureFieldAccess(fa)): {
				return true;
			}
			case TNew(_) | TCall(_): {
				return true;
			}
			case TBinop(op, _, _) if(op.match(OpAssignOp(_)) || op == OpAssign): {
				return true;
			}
			case TUnop(op, _, _) if(op == OpIncrement || op == OpDecrement): {
				return true;
			}
			case TReturn(_), TBreak, TContinue, TThrow(_): {
				return true;
			}
			case TCast(_, m) if(m != null): {
				return true;
			}
			case TArray(_), TEnumParameter(_), TEnumIndex(_),
				TCast(_, null), TBinop(_, _, _), TUnop(_, _, _),
				TParenthesis(_), TMeta(_), TWhile(_),
				TField(_, _), TIf(_), TTry(_),
				TSwitch(_), TArrayDecl(_), TBlock(_),
				TObjectDecl(_), TVar(_):
			{
				var hasEffect = false;
				TypedExprTools.iter(expr, function(subExpr) {
					if(hasSideEffects(subExpr)) {
						hasEffect = true;
					}
				});
				return hasEffect;
			}
			case _: {
				return false;
			}
		}
	}

	/**
		Processes a block's element list, removing pure (side-effect-free)
		expressions that don't contribute to the program state. The result
		is built in reverse order and must be reversed by the caller.
	**/
	public static function blockElement(acc: Array<TypedExpr>, el: Array<TypedExpr>): Array<TypedExpr> {
		if(el.length == 0) {
			return acc;
		}

		final head = el[0];
		final tail = el.slice(1);
		switch(head.expr) {
			case TBinop(OpAssign, { expr: TLocal(v1) }, { expr: TLocal(v2) }) if(v1 == v2): {
				return blockElement(acc, tail);
			}
			case TBinop(op, _, _) if(op.match(OpAssignOp(_)) || op == OpAssign): {
				return blockElement([head].concat(acc), tail);
			}
			case TUnop(op, _, _) if(op == OpIncrement || op == OpDecrement): {
				return blockElement([head].concat(acc), tail);
			}
			case TLocal(_): {
				return blockElement(acc, tail);
			}
			case TField(_, fa) if(!PurityState.isPureFieldAccess(fa)): {
				return blockElement([head].concat(acc), tail);
			}
			case TFunction(_), TConst(_), TTypeExpr(_): {
				return blockElement(acc, tail);
			}
			case TMeta(meta, _) if(PurityState.getPurityFromMeta(meta) == Pure): {
				return blockElement(acc, tail);
			}
			case TIf({ expr: TConst(TBool(t)) }, e1, e2): {
				if(t) {
					return blockElement(acc, [e1].concat(tail));
				} else {
					return switch(e2) {
						case null: blockElement(acc, tail);
						case e: blockElement(acc, [e.trustMe()].concat(tail));
					}
				}
			}
			case TSwitch(e, cases, edef): {
				final opt = checkConstantSwitch({e: e, cases: cases, edef: edef});
				if(opt != null) {
					return blockElement(acc, [opt.trustMe()].concat(tail));
				} else {
					return blockElement([head].concat(acc), tail);
				}
			}
			case TParenthesis(e1), TMeta(_, e1), TCast(e1, null), TField(e1, _), TUnop(_, _, e1), TEnumIndex(e1), TEnumParameter(e1, _, _): {
				return blockElement(acc, [e1].concat(tail));
			}
			case TArray(e1, e2), TBinop(_, e1, e2): {
				return blockElement(acc, [e1, e2].concat(tail));
			}
			case TArrayDecl(el1): {
				return blockElement(acc, el1.concat(tail));
			}
			case TCall({ expr: TField(_, FEnum(_)) }, el1): {
				return blockElement(acc, el1.concat(tail));
			}
			case TObjectDecl(fl): {
				final values = [for(f in fl) f.expr];
				return blockElement(acc, values.concat(tail));
			}
			case TIf(e1, e2, null) if(!hasSideEffects(e2)): {
				return blockElement(acc, [e1].concat(tail));
			}
			case TIf(e1, e2, e3) 
				if(e3 != null && !hasSideEffects(e2) && !hasSideEffects(e3)): {
				return blockElement(acc, [e1].concat(tail));
			}
			case TBlock([]): {
				return blockElement(acc, tail);
			}
			case TBlock([e1]) if(!e1.expr.match(TVar(_, _))): {
				return blockElement(acc, [e1].concat(tail));
			}
			case TBlock(el1): {
				final r: Array<TypedExpr> = OptimizerTexpr.blockElement([], el1);
				r.reverse();
				if(r.length == 0) {
					return blockElement(acc, tail);
				}
				if(hasVarDecl(r)) {
					return blockElement([head.copy(TBlock(r))].concat(acc), tail);
				}
				return blockElement(acc, r.concat(tail));
			}
			case _: {
				return blockElement([head].concat(acc), tail);
			}
		}
	}

	static function hasVarDecl(el: Array<TypedExpr>): Bool {
		for(e in el) {
			if(e.expr.match(TVar(_, _))) {
				return true;
			}
		}
		return false;
	}

	static function extractConstantValue(e: TypedExpr): Null<TypedExpr> {
		switch(e.expr) {
	   		case TConst(ct): {
				switch(ct) {
					case TInt(_), TFloat(_), TString(_), TBool(_), TNull: {
						return e;
					}
					case TThis, TSuper: {
						return null;
					}
				}
			}
			case TField(_, FStatic(c, cf)):
				switch(cf.get().kind) {
					case FVar(_, write) if(write == AccNever): {
						final ex = cf.get()?.expr();
						if(ex != null) {
							return extractConstantValue(ex.trustMe());
						} else {
							return null;
						}
					}
					case _: {}
				}
				return null;
			case TField(_, FEnum(_)): {
				return e;
			}
			case TParenthesis(e1): {
				return extractConstantValue(e1);
			}
			case _: {
				return null;
			}
		}
	}


	static function checkConstantSwitch(
		switchData: { e: TypedExpr, cases: Array<TSwitchCase>, edef: Null<TypedExpr> }
	): Null<TypedExpr> {
		function loop(e1: TypedExpr, cases: Array<TSwitchCase>): Null<TypedExpr> {
			for(case_ in cases) {
				final resolved: Array<TypedExpr> = [];
				for(e2 in case_.values) {
					final c = extractConstantValue(e2);
					if(c == null) {
						return null;
					}
					resolved.push(c);
				}

				for(e2 in resolved) {
					if(e1.equals(e2)) {
						return case_.expr;
					}
				}
			}

			return switchData.edef;
		}

		function isEmpty(e: TypedExpr): Bool {
			return switch(e.expr) {
				case TBlock([]): true;
				case _: false;
			}
		}

		function isEmptyDefault(): Bool {
			if(switchData.edef == null) {
				return true;
			}

			return isEmpty(switchData.edef);
		}

		final subject = switchData.e;
		switch(subject.expr) {
			case TConst(ct): {
				switch(ct) {
					case TSuper, TThis: {
						return null;
					}
					case _: {
						return loop(subject, switchData.cases);
					}
				}
			}
			case _: {
				var allEmpty = true;
				for(case_ in switchData.cases) {
					if(!isEmpty(case_.expr)) {
						allEmpty = false;
						break;
					}
				}

				if(allEmpty && isEmptyDefault()) {
					return switchData.e;
				}

				return null;
			}
		}
	}
}

#end

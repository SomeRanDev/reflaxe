package reflaxe.preprocessors.implementations;

// =======================================================
// * UnnecessaryVarDeclRemover
// =======================================================

#if (macro || reflaxe_runtime)

import haxe.macro.Expr;
import haxe.macro.Type;

using reflaxe.helpers.ModuleTypeHelper;
using reflaxe.helpers.NameMetaHelper;
using reflaxe.helpers.NullHelper;
using reflaxe.helpers.NullableMetaAccessHelper;
using reflaxe.helpers.TypedExprHelper;

/**
	Removes unnecessary variable declarations for variables
	that are unused until a reassignment later in the same scope.
**/
class MarkUnusedVariablesImpl {
	var exprList: Array<TypedExpr>;

	public static function mark(list: Array<TypedExpr>): Array<TypedExpr> {
		final muv = new MarkUnusedVariablesImpl(list);
		var result = muv.markUnusedLocalVariables();
		while(muv.foundUnused) {
			result = muv.markUnusedLocalVariables();
		}
		return result;
	}

	public function new(list: Array<TypedExpr>) {
		exprList = list;
	}

	var foundUnused: Bool = false;
	var declaredVars: Map<Int, TVar> = [];
	var declaredVarPos: Map<Int, Position> = [];
	var usedVarIds: Map<Int, Bool> = [];

	/**
		Returns a modified version of the input expressions with the optimization applied.
	**/
	public function markUnusedLocalVariables(): Array<TypedExpr> {
		foundUnused = false;
		declaredVars = [];
		declaredVarPos = [];
		usedVarIds = [];

		for(e in exprList) {
			iter(e);
		}

		for(id => tvar in declaredVars) {
			if(!usedVarIds.exists(id) && !tvar.meta.maybeHas("-reflaxe.unused")) {
				tvar.meta.maybeAdd("-reflaxe.unused", [], declaredVarPos.get(id).trustMe());
				foundUnused = true;
			}
		}

		return exprList;
	}

	function iter(te: TypedExpr) {
		switch(te.expr) {
			case TVar(tvar, maybeExpr): {
				if(tvar.meta.maybeHas("-reflaxe.unused")) {
					if(maybeExpr == null || !maybeExpr.isMutator()) {
						return;
					}
				} else if(!declaredVars.exists(tvar.id)) {
					declaredVars.set(tvar.id, tvar);
					declaredVarPos.set(tvar.id, te.pos);
				}
			}
			case TLocal(tvar): {
				usedVarIds.set(tvar.id, true);
			}
			case _:
		}

		haxe.macro.TypedExprTools.iter(te, iter);
	}
}

#end

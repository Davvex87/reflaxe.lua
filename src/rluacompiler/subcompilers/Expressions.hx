package rluacompiler.subcompilers;

#if (macro || rlua_runtime)
import reflaxe.DirectToStringCompiler;
import reflaxe.data.ClassFuncData;
import reflaxe.data.ClassVarData;
import reflaxe.data.EnumOptionData;
import reflaxe.ReflectCompiler;
import haxe.macro.Expr;
import rluacompiler.utils.CodeBuf;
import haxe.macro.Type;
import haxe.macro.TypedExprTools;
import reflaxe.helpers.ArrayHelper;

using rluacompiler.utils.ModuleUtils;
using reflaxe.helpers.TypedExprHelper;
using StringTools;

class Expressions extends SubCompiler
{
	/**
		Returns `ident` in a form that is always valid Lua.
		- Plain name: `.ident` when `allowDotAccess` (field access), `ident` otherwise (table key).
		- Reserved keyword: `["ident"]`, valid both as a field access and as a table key.
	**/
	public function getSafeIdent(ident:String, allowDotAccess:Bool = false):String
	{
		@:privateAccess
		final reserved = main.reservedVarNameMap != null && main.reservedVarNameMap.exists(ident);
		if (!reserved)
		{
			if (allowDotAccess)
				return '.$ident';
			else
				return ident;
		}

		return '["$ident"]';
	}

	public function needsStringLookup(ident:String):Bool
		return getSafeIdent(ident, false) != ident;

	function isRestType(t:Type):Bool
	{
		if (t == null)
			return false;

		return switch (t)
		{
			case TMono(inner): var resolved = inner == null ? null : inner.get(); resolved != null && isRestType(resolved);
			case TType(typeDef, _):
				isRestType(typeDef.get().type);
			case TAbstract(typeDef, _): var abstractType = typeDef.get(); abstractType.name == "Rest" && (ArrayHelper.equals(abstractType.pack, ["haxe"])
					|| ArrayHelper.equals(abstractType.pack, ["haxe", "extern"]));
			case TInst(typeDef, _): var classType = typeDef.get(); classType.name == "Rest" && (ArrayHelper.equals(classType.pack, ["haxe"])
					|| ArrayHelper.equals(classType.pack, ["haxe", "extern"]));
			case _:
				false;
		}
	}

	function extractRestArgs(expr:TypedExpr):Null<Array<TypedExpr>>
		return switch (expr.expr)
		{
			case TArrayDecl(args):
				args;
			case TParenthesis(inner):
				extractRestArgs(inner);
			case _:
				null;
		}

	function resolveFunctionType(t:Type):Null<Type>
	{
		if (t == null)
			return null;

		return switch (t)
		{
			case TFun(_, _):
				t;
			case TMono(inner):
				var resolved = inner == null ? null : inner.get();
				resolveFunctionType(resolved);
			case TType(typeDef, _):
				resolveFunctionType(typeDef.get().type);
			case TLazy(f):
				resolveFunctionType(f());
			case _:
				null;
		}
	}

	function inferFunctionType(callExpr:TypedExpr):Null<Type>
	{
		if (callExpr == null)
			return null;

		return switch (callExpr.expr)
		{
			case TLocal(v):
				v.t;
			case TField(_, fieldAccess):
				switch (fieldAccess)
				{
					case FInstance(_, _, cf): cf.get().type;
					case FStatic(_, cf): cf.get().type;
					case FAnon(cf): cf.get().type;
					case FClosure(_, cf): cf.get().type;
					case FEnum(_, ef): ef.type;
					case FDynamic(_): null;
				}
			case TParenthesis(inner):
				inferFunctionType(inner);
			case TCast(inner, _):
				inferFunctionType(inner);
			case TFunction(tfunc):
				tfunc.t;
			case _:
				null;
		}
	}

	function shouldUnpackRestArg(arg:TypedExpr):Bool
	{
		if (arg == null)
			return false;

		if (extractRestArgs(arg) != null)
			return false;

		if (isRestType(arg.t))
			return true;

		return isArrayType(arg.t);
	}

	function compileCallArgs(callExpr:TypedExpr, args:Array<TypedExpr>, compileArg:TypedExpr->String):Array<String>
	{
		var compiledArgs:Array<String> = [];
		var callType = callExpr == null ? null : callExpr.t;
		if (callType == null)
			callType = inferFunctionType(callExpr);
		callType = resolveFunctionType(callType);
		if (callType == null)
			return args.map(arg -> compileArg(arg));

		switch (callType)
		{
			case TFun(fnArgs, _):
				if (fnArgs.length > 0 && isRestType(fnArgs[fnArgs.length - 1].t) && args.length >= fnArgs.length)
				{
					var restIndex = fnArgs.length - 1;
					for (i in 0...restIndex)
						compiledArgs.push(compileArg(args[i]));

					var restArgs = extractRestArgs(args[restIndex]);
					if (restArgs != null)
						for (restArg in restArgs)
							compiledArgs.push(compileArg(restArg));
					else if (args.length == fnArgs.length && shouldUnpackRestArg(args[restIndex]))
						compiledArgs.push('unpack(${compileArg(args[restIndex])})');
					else
						compiledArgs.push(compileArg(args[restIndex]));

					for (i in restIndex + 1...args.length)
						compiledArgs.push(compileArg(args[i]));

					return compiledArgs;
				}
			case _:
		}

		return args.map(arg -> compileArg(arg));
	}

	var exprDepth:Int = 0;

	public function compileExpressionImpl(expr:TypedExpr, depth:Int, ?previous:TypedExpr):Null<String>
	{
		function exprImpl(e:TypedExpr, depthOffset:Int = 0):Null<String>
			return compileExpressionImpl(e, depth + depthOffset, expr);

		return switch (expr.expr)
		{
			case TConst(c):
				switch (c)
				{
					case TInt(i):
						Std.string(i);

					case TFloat(s):
						Std.string(s);

					case TString(s):
						s = StringTools.replace(s, "\\", "\\\\");
						s = StringTools.replace(s, "\"", "\\\"");
						s = StringTools.replace(s, "\t", "\\t");
						s = StringTools.replace(s, "\n", "\\n");
						s = StringTools.replace(s, "\r", "\\r");
						'"$s"';

					case TBool(b):
						Std.string(b);

					case TNull:
						"nil";

					case TThis:
						"self";

					case TSuper:
						"__super__";

					default:
						null;
				}

			case TLocal(v):
				compileVarName(v.name);

			case TArray(e1, e2):
				var num = switch (e2.expr)
				{
					case TConst(c):
						switch (c)
						{
							case TInt(i):
								i;
							case _:
								null;
						}
					case _:
						null;
				}
				var m = getTypeMetadatas(e1.t);
				var arr = m?.has(":luaIndexArray");
				var finalV = null;
				exprDepth++;
				if (num != null)
					finalV = '${exprImpl(e1)}[${num + (arr ? 1 : 0)}]';
				else
					finalV = '${exprImpl(e1)}[${exprImpl(e2)}${arr ? '+1' : ''}]';
				exprDepth--;
				return finalV;

			case TBinop(op, e1, e2):
				switch (op)
				{
					case OpAssignOp(op):
						exprDepth++;
						var finalV = '${exprImpl(e1)} = ${exprImpl(e1)} ${compileOperatorImpl(op, e1, e2)} ${exprImpl(e2)}';
						exprDepth--;
						return finalV;
					case OpAssign if (getAssignTarget(e2) != null):
						var target = getAssignTarget(e2);
						exprDepth++;
						var finalV = '${exprImpl(e2)}\n${exprImpl(e1)} = ${exprImpl(target)}';
						exprDepth--;
						return finalV;
					default:
						exprDepth++;
						var finalV = '${exprImpl(e1)} ${compileOperatorImpl(op, e1, e2)} ${exprImpl(e2)}';
						exprDepth--;
						return finalV;
				}

			case TField(e, fa):
				var finalV = null;
				exprDepth++;
				switch (fa)
				{
					case FInstance(c, params, cf):
						var field = cf.get();
						var fname = field.name;
						var accessor = switch (field.kind)
						{
							case FMethod(_) if (!e.expr.match(TConst(TSuper)) && !field.meta.has(":luaDotMethod")):
								if (previous != null) switch (previous.expr)
								{
									case TBinop(OpAssign, e1, _) | TBinop(OpAssignOp(_), e1, _) if (e1 == expr): ".";
									default: ":";
								}
								else ":";
							case FVar(_, _): ".";
							default: ".";
						}
						var code = main.compileNativeVariableCodeMetaWithAccessor(e, fname, accessor);
						if (code != null) finalV = code; else finalV = '${exprImpl(e)}${safeFieldAccess(fname, accessor)}';
					case FStatic(c, cf):
						var clsf = cf.get();
						var fname = clsf.name;
						var code = main.compileNativeVariableCodeMetaWithAccessor(e, fname, ".");
						if (code != null) finalV = code; else
						{
							var cls = c.get();
							if (cls.name.endsWith("_Fields_") && clsf.isExtern)
								finalV = compileVarName(fname, e, clsf);
							else if (cls.name.length == 0)
								finalV = compileVarName(fname, e, clsf);
							else
								finalV = '${cls.extractName()}${getSafeIdent(fname, true)}';
						}
					case FAnon(cf):
						var fname = cf.get().name;
						var accessor = switch (cf.get().kind)
						{
							case FMethod(_) if (!e.expr.match(TConst(TSuper)) && !cf.get().meta.has(":luaDotMethod")):
								if (previous != null) switch (previous.expr)
								{
									case TBinop(OpAssign, e1, _) | TBinop(OpAssignOp(_), e1, _) if (e1 == expr): ".";
									default: ":";
								}
								else ":";
							case FVar(_, _): ".";
							default: ".";
						}
						finalV = '${exprImpl(e)}${safeFieldAccess(fname, accessor)}';
					case FDynamic(s):
						finalV = '${exprImpl(e)}${getSafeIdent(s, true)}';
					case FClosure(c, cf):
						var field = cf.get();
						var fieldCode = getSafeIdent(field.name, true);
						if (!field.kind.match(FMethod(_)) || field.meta.has(":luaDotMethod"))
							finalV = '${exprImpl(e)}$fieldCode';
						else if (e.expr.match(TConst(TThis)))
							finalV = 'function(...) return self$fieldCode(self, ...) end';
						finalV = '(function(o) return function(...) return o$fieldCode(o, ...) end end)(${exprImpl(e)})';
					case FEnum(en, ef):
						finalV = '${en.get().extractName()}${getSafeIdent(ef.name, true)}';
				}
				exprDepth--;
				return finalV;

			case TTypeExpr(m):
				switch (m)
				{
					case TClassDecl(c):
						c.get().name;
					case TEnumDecl(e):
						e.get().name;
					case TTypeDecl(t):
						t.get().name;
					case TAbstract(a):
						a.get().name;
				}

			case TParenthesis(e):
				var finalV = null;
				exprDepth++;
				finalV = '(${exprImpl(e)})';
				exprDepth--;
				return finalV;

			case TObjectDecl(fields):
				exprDepth++;
				// Table keys use the bare form (`name = v`) or `["name"] = v`; `.name = v` is not valid Lua.
				var fieldStrs = fields.map(f -> '${getSafeIdent(f.name, false)} = ${exprImpl(f.expr)}');
				exprDepth--;
				if (fieldStrs.length == 0)
					return '{}';

				var buff:CodeBuf = new CodeBuf();

				buff += '{${buff.enter}';
				buff += fieldStrs.join(",\n");
				buff += '${buff.leave}}';
				buff;

			case TArrayDecl(el):
				exprDepth++;
				var elements = el.map(e -> exprImpl(e));
				exprDepth--;
				'{${elements.join(", ")}}';

			case TCall(e, el):
				var code = main.compileNativeFunctionCodeMeta(e, el);
				if (code != null)
					return code;

				switch (e.expr)
				{
					case TIdent(s):
						switch (s)
						{
							case "__lua__":
								return parseUntypedSyntaxCode(el);
							case _:
						}

					case TField(e, fa):
						switch (fa)
						{
							case FStatic(c, cf):
								if (c.get().name == "Syntax" && cf.get().name == "code") return parseUntypedSyntaxCode(el);
							case _:
						}
					case _:
				};
				exprDepth++;

				var colonObj = reservedColonCallObject(e);
				if (colonObj != null)
				{
					var objCode = exprImpl(colonObj);
					var fieldCode = getSafeIdent(switch (e.expr)
					{
						case TField(_, FInstance(_, _, cf) | FAnon(cf)): cf.get().name;
						case _: throw "unreachable";
					}, true);
					var args = compileCallArgs(e, el, arg -> exprImpl(arg));
					exprDepth--;

					if (colonObj.expr.match(TLocal(_) | TConst(TThis) | TTypeExpr(_)))
						return '$objCode$fieldCode(${[objCode].concat(args).join(", ")})';
					return '(function(o, ...) return o$fieldCode(o, ...) end)($objCode${args.length > 0 ? ", " + args.join(", ") : ""})';
				}

				var field = exprImpl(e);

				var isSuperCall:Bool = field.startsWith("__super__");

				if (field == "__super__")
					field += ".__constructor";

				var args = compileCallArgs(e, el, arg -> exprImpl(arg));
				if (isSuperCall)
					args.insert(0, "self");
				exprDepth--;
				'$field(${args.join(", ")})';

			case TNew(c, params, el):
				var code = main.compileNativeFunctionCodeMeta(expr, el);
				if (code != null)
					return code;
				exprDepth++;
				var args = el.map(arg -> exprImpl(arg));
				exprDepth--;
				'${c.get().name}.new(${args.join(", ")})';

			case TUnop(op, postFix, e):
				switch (op)
				{
					case OpIncrement:
						exprDepth++;
						var exprStr = exprImpl(e);
						exprDepth--;
						if (exprDepth == 0)
							return '${exprStr} = ${exprStr} + 1;';
						if (postFix)
						{
							var tempVar = '__temp_${Std.random(100000)}';
							'(function() local ${tempVar} = ${exprStr}; ${exprStr} = ${exprStr} + 1; return ${tempVar} end)()';
						}
						else '(function() ${exprStr} = ${exprStr} + 1; return ${exprStr} end)()';

					case OpDecrement:
						exprDepth++;
						var exprStr = exprImpl(e);
						exprDepth--;
						if (exprDepth == 0)
							return '${exprStr} = ${exprStr} - 1;';

						if (postFix)
						{
							var tempVar = '__temp_${Std.random(100000)}';
							'(function() local ${tempVar} = ${exprStr}; ${exprStr} = ${exprStr} - 1; return ${tempVar} end)()';
						}
						else '(function() ${exprStr} = ${exprStr} - 1; return ${exprStr} end)()';

					case OpNot:
						var finalV = null;
						exprDepth++;
						finalV = 'not ${exprImpl(e)}';
						exprDepth--;
						return finalV;

					case OpNeg:
						var finalV = null;
						exprDepth++;
						finalV = '-${exprImpl(e)}';
						exprDepth--;
						return finalV;

					case OpNegBits:
						exprDepth++;
						var finalV = '~${exprImpl(e)}';
						exprDepth--;
						return finalV;

					default:
						throw 'Unary operator ${op} not implemented';
				}

			case TFunction(tfunc):
				var buff:CodeBuf = new CodeBuf();
				var args = tfunc.args.map(arg -> isRestType(arg.v.t) ? "..." : arg.v.name);
				if (previous != null)
					switch (previous.expr)
					{
						case TBinop(OpAssign, e1, _) if (isMethodField(e1)): args.unshift("self");
						default:
					}
				var body = exprImpl(tfunc.expr, 1);

				var defaultValInit = "";
				for (arg in tfunc.args)
				{
					if (arg.value != null && !arg.value.isNullExpr())
					{
						var argName = compileVarName(arg.v.name);
						var defaultExpr = exprImpl(arg.value);
						defaultValInit += 'if (${argName} == nil) then ${argName} = ${defaultExpr}; end\n';
					}
				}
				body = defaultValInit + body;

				buff += '(function(${args.join(", ")})${buff.enter}';
				buff += body;
				buff += '${buff.leave}end)';
				buff;

			case TVar(v, expr):
				var finalV = null;
				exprDepth++;
				var vname = compileVarName(v.name, expr);
				if (expr != null)
					finalV = 'local ${vname} = ${exprImpl(expr)}';
				else
					finalV = 'local ${vname}';
				exprDepth--;
				return finalV;

			case TBlock(el):
				var alreadyHasBlock = previous != null && switch (previous.expr)
				{
					case TBlock(_): true;
					case TFor(_, _, _): true;
					case TIf(_, _, _): true;
					case TFunction(_): true;
					case TWhile(_, _, _): true;
					case TSwitch(_, _, _): true;
					case TTry(_, _): true;
					default: false;
				};

				el = truncateAfterTerminator(el);

				var statements = el.map(e ->
				{
					var curDepth = exprDepth;
					exprDepth -= curDepth;
					var compiled = exprImpl(e, alreadyHasBlock ? 0 : 1);
					exprDepth += curDepth;
					return compiled;
					// return alreadyHasBlock ? compiled : indent(depth + 1) + compiled;
				}).filter(s -> s != null && s != "");

				statements = statements.map(s -> s.endsWith(";") ? s : '$s;');

				if (statements.length < 1)
					return "";

				var buff:CodeBuf = new CodeBuf();

				if (depth == 0 || alreadyHasBlock)
					buff += statements.join('\n');
				else
				{
					// buff += 'do\n${statements.join('\n')}\nend';
					buff += 'do${buff.enter}';
					buff += statements.join('\n');
					buff += '${buff.leave}end';
				}

				buff;

			case TFor(v, e1, e2):
				var buff:CodeBuf = new CodeBuf();

				exprDepth++;
				var body = exprImpl(e2, 1);
				exprDepth--;

				var curDepth = exprDepth;
				exprDepth -= curDepth;
				// 'for ${v.name} in ${exprImpl(e1)} do\n${body}\nend';
				buff += 'for ${v.name} in ${exprImpl(e1)} do${buff.enter}';
				exprDepth += curDepth;
				buff += body;
				buff += '${buff.leave}end';
				buff;

			case TIf(econd, eif, eelse):
				var buff:CodeBuf = new CodeBuf();

				exprDepth++;
				buff += 'if ${exprImpl(econd)} then${buff.enter}';
				exprDepth--;
				var curDepth = exprDepth;
				exprDepth -= curDepth;
				buff += exprImpl(eif, 1);
				exprDepth += curDepth;

				if (eelse != null && !isEmptyBlock(eelse))
				{
					var nextIsIf = eelse.expr.match(TIf(_, _, _));
					buff += '${buff.leave}else';
					if (!nextIsIf)
						buff += '${buff.enter}';
					var curDepth = exprDepth;
					exprDepth -= curDepth;
					buff += exprImpl(eelse, 1);
					exprDepth += curDepth;
					if (!nextIsIf)
						buff += '${buff.leave}end';
				}
				else
					buff += '${buff.leave}end';

				buff;

			case TWhile(econd, e, normalWhile):
				var buff:CodeBuf = new CodeBuf();

				var curDepth = exprDepth;
				exprDepth -= curDepth;
				var body = exprImpl(e, 1);
				exprDepth += curDepth;
				if (normalWhile)
				{
					exprDepth++;
					buff += 'while ${exprImpl(econd)} do${buff.enter}';
					exprDepth--;
					buff += body;
					buff += '${buff.leave}end';
				}
				else
				{
					buff += 'repeat${buff.enter}';
					buff += body;
					exprDepth++;
					buff += '${buff.leave}until not (${exprImpl(econd)})';
					exprDepth--;
				}

				buff;

			case TSwitch(e, cases, edef):
				// Lua doesn't have switch, so we'll compile to if-elseif chain
				var buff:CodeBuf = new CodeBuf();
				exprDepth++;
				var switchVar = exprImpl(e);
				exprDepth--;
				var result = "";
				var first = true;

				for (c in cases)
				{
					exprDepth++;
					var conditions = c.values.map(v -> '${switchVar} == ${exprImpl(v)}');
					exprDepth--;
					var condStr = conditions.join(' or ');
					var curDepth = exprDepth;
					exprDepth -= curDepth;
					var caseBody = exprImpl(c.expr, 1);
					exprDepth += curDepth;

					if (first)
					{
						buff += 'if ${condStr} then${buff.enter}';
						buff += caseBody;
						first = false;
					}
					else
					{
						buff += '${buff.leave}elseif ${condStr}';
						buff += ' then${buff.enter}';
						buff += caseBody;
					}
				}

				if (edef != null && !isEmptyBlock(edef))
				{
					buff += buff.leave;
					buff += 'else${buff.enter}';
					var curDepth = exprDepth;
					exprDepth -= curDepth;
					buff += exprImpl(edef, 1);
					exprDepth += curDepth;
				}

				buff += '${buff.leave}end';
				buff;

			case TTry(e, catches):
				// Lua doesn't have try-catch, we'll use pcall
				var buff:CodeBuf = new CodeBuf();

				var hasReturn = getReturnExpr(e) != null;

				buff += 'local success, result = pcall(function()${buff.enter}';
				var curDepth = exprDepth;
				exprDepth -= curDepth;
				buff += exprImpl(e);
				exprDepth += curDepth;
				buff += '${buff.leave}end)\n';

				if (catches.length > 0)
				{
					buff += 'if not success then${buff.enter}';
					for (c in catches)
					{
						var curDepth = exprDepth;
						exprDepth -= curDepth;
						var catchBody = exprImpl(c.expr, 1);
						exprDepth += curDepth;
						buff += 'local ${c.v.name} = result\n';
						buff += '${catchBody}';
					}
					if (hasReturn)
					{
						buff += '${buff.leave}else';
						buff += '${buff.enter}return result';
					}
					buff += '${buff.leave}end';
				}

				buff;

			case TReturn(e):
				var finalV = null;
				exprDepth++;
				if (e != null)
					finalV = 'return ${exprImpl(e)}';
				else
					finalV = 'return';
				exprDepth--;
				finalV;

			case TBreak:
				'break';

			case TContinue:
				'goto continue'; // Lua 5.2+ has goto

			case TThrow(e):
				var finalV = null;
				exprDepth++;
				finalV = 'error(${exprImpl(e)})';
				exprDepth--;
				finalV;

			case TCast(e, m):
				// In Lua, casting is usually just returning the value
				exprImpl(e);

			case TMeta(m, e1):
				// Metadata is usually ignored in compilation
				exprImpl(e1);

			case TEnumParameter(e1, ef, index):
				'${exprImpl(e1)}[${index + 1}]'; // Lua arrays are 1-indexed

			case TEnumIndex(e1):
				'${exprImpl(e1)}._index';

			case TIdent(s):
				compileVarName(s);

			default:
				null; // throw new NotImplementedException('${expr.expr} has not yet been defined to be compiled');
		}
	}

	inline function compileVarName(name:String, expr:Null<TypedExpr> = null, field:Null<ClassField> = null):String
	{
		return main.compileVarName(name, expr, field);
	}

	function safeFieldAccess(fname:String, accessor:String):String
	{
		if (accessor == ":")
			return needsStringLookup(fname) ? getSafeIdent(fname, true) : ':$fname';
		return getSafeIdent(fname, true);
	}

	function reservedColonCallObject(callee:TypedExpr):Null<TypedExpr>
	{
		return switch (callee.expr)
		{
			case TField(obj, FInstance(_, _, cf) | FAnon(cf)):
				final field = cf.get();
				final isColon = field.kind.match(FMethod(_)) && !obj.expr.match(TConst(TSuper)) && !field.meta.has(":luaDotMethod");
				if (isColon
					&& needsStringLookup(field.name)
					&& main.compileNativeVariableCodeMetaWithAccessor(callee, field.name, ":") == null) obj; else null;
			case _:
				null;
		}
	}

	private var _lastRetExpr:Null<TypedExpr> = null;

	public function getReturnExpr(expr:TypedExpr):TypedExpr
	{
		_lastRetExpr = null;
		TypedExprTools.iter(expr, _iterExpr);
		return _lastRetExpr;
	}

	private function _iterExpr(expr:TypedExpr):Void
	{
		switch (expr.expr)
		{
			case TReturn(e):
				_lastRetExpr = expr;
			case TFunction(tfunc):
			default:
				TypedExprTools.iter(expr, getReturnExpr);
		}
	}

	/** Drops every statement after the first `return` or `break` of a block. **/
	function truncateAfterTerminator(el:Array<TypedExpr>):Array<TypedExpr>
	{
		for (i in 0...el.length)
		{
			if (isBlockTerminator(el[i]) && i < el.length - 1)
				return el.slice(0, i + 1);
		}
		return el;
	}

	function isBlockTerminator(expr:TypedExpr):Bool
	{
		return switch (expr.expr)
		{
			case TReturn(_) | TBreak: true;
			case TMeta(_, e) | TParenthesis(e): isBlockTerminator(e);
			case _: false;
		}
	}

	public function isEmptyBlock(expr:TypedExpr)
		return switch (expr.expr)
		{
			case TBlock(el):
				el.length == 0;
			case _:
				false;
		}

	public function isMethodField(expr:Null<TypedExpr>):Bool
	{
		if (expr == null)
			return false;
		return switch (expr.expr)
		{
			case TField(_, fa): switch (fa)
				{
					case FInstance(_, _, cf) | FAnon(cf): switch (cf.get().kind)
						{
							case FMethod(_): true;
							default: false;
						}
					default: false;
				}
			default: false;
		};
	}

	public function isArrayType(t:Type)
		return switch (t)
		{
			case TMono(t):
				isArrayType(t.get());
			case TFun(args, ret):
				isArrayType(ret);
			case TAbstract(t1, [inner]) if (isNullAbstract(t1.get())):
				isArrayType(inner);
			case TAbstract(t1, params):
				var impl = t1.get().impl;
				if (impl == null)
					return false;
				impl.get().name == "Array";
			case TInst(t, params):
				t.get().name == "Array";
			case _:
				false;
		}

	public function isStringType(t:Type)
	{
		if (t == null)
			return false;
		return switch (t)
		{
			case TMono(t):
				isStringType(t.get());
			case TType(_, _) | TLazy(_):
				isStringType(haxe.macro.TypeTools.follow(t, true));
			case TFun(args, ret):
				isStringType(ret);
			case TAbstract(t1, params):
				var impl = t1.get().impl;
				if (impl == null)
					return false;
				impl.get().name == "String";
			case TInst(t, params):
				t.get().name == "String";
			case _:
				false;
		}
	}

	public function isStringExpr(e:TypedExprDef):Bool
		return switch (e)
		{
			case TConst(c):
				switch (c)
				{
					case TString(s):
						true;
					case _:
						false;
				}
			case TLocal(v):
				isStringType(v.t);
			case TArray(e1, e2):
				isStringExpr(e1.expr);
			case TBinop(op, e1, e2): isStringExpr(e1.expr) || isStringExpr(e2.expr);
			case TField(e, fa):
				switch (fa)
				{
					case FInstance(c, params, cf):
						isStringType(cf.get().type);
					case FStatic(c, cf):
						isStringType(cf.get().type);
					case FAnon(cf):
						isStringType(cf.get().type);
					case FClosure(c, cf):
						isStringType(cf.get().type);
					case FEnum(e, ef):
						isStringType(ef.type);
					case _:
						false;
				}
			case TParenthesis(e):
				isStringExpr(e.expr);
			case TCall(e, el):
				isStringExpr(e.expr);
			case TBlock(el): el.length > 0 && isStringExpr(el[el.length - 1].expr);
			case TCast(e, m):
				switch (m)
				{
					case TClassDecl(c):
						c.get().name == "String";
					case _:
						false;
				}
			case TReturn(e): e != null && isStringExpr(e.expr);
			case _:
				false;
		}

	public function getTypeMetadatas(t:Type):Null<MetaAccess>
		return switch (t)
		{
			case TMono(ty):
				final inner = ty.get();
				if (inner == null) null; else getTypeMetadatas(inner);
			case TEnum(t, _):
				t.get().meta;
			case TInst(t, _):
				t.get().meta;
			case TType(t, _):
				getTypeMetadatas(t.get().type);
			case TFun(_, _):
				null;
			case TAnonymous(_):
				null;
			case TDynamic(ty):
				if (ty == null) null; else getTypeMetadatas(ty);
			case TLazy(f):
				getTypeMetadatas(f());
			case TAbstract(t, [inner]) if (isNullAbstract(t.get())):
				getTypeMetadatas(inner);
			case TAbstract(t, _):
				t.get().meta;
		}

	static inline function isNullAbstract(a:AbstractType):Bool
	{
		return a.name == "Null" && a.pack.length == 0;
	}

	function getAssignTarget(e:TypedExpr):Null<TypedExpr>
	{
		return switch (e.expr)
		{
			case TBinop(OpAssign | OpAssignOp(_), left, _): left;
			case TParenthesis(inner) | TMeta(_, inner): getAssignTarget(inner);
			default: null;
		}
	}

	public function compileOperatorImpl(op:Binop, e1:TypedExpr, e2:TypedExpr)
	{
		return switch (op)
		{
			case OpAdd:
				if (isStringExpr(e1.expr) || isStringExpr(e2.expr))
					return "..";
				"+";
			case OpMult: "*";
			case OpDiv: "/";
			case OpSub: "-";
			case OpAssign: "=";
			case OpAssignOp(op): compileOperatorImpl(op, e1, e2) + "=";
			case OpEq: "==";
			case OpNotEq: "~=";
			case OpGt: ">";
			case OpGte: ">=";
			case OpLt: "<";
			case OpLte: "<=";
			case OpBoolAnd: "and";
			case OpBoolOr: "or";
			case OpMod: "%";
			case OpIn: "in";
			case OpNullCoal: "or";

			// Moved to src/rluacompiler/preprocessors/implementations/ConvertBitwiseOperators.hx
			//  Lua 5.1 does not have bitwise operators, patch using the bit library instead
			//  still keeping this here for other subsets which do support bitwise operators like Lua 5.3
			case OpAnd: "&";
			case OpOr: "|";
			case OpXor: "^";
			case OpShl: "<<";
			case OpShr: ">>";
			case OpUShr: ">>";
			default:
				throw '$op has not yet been defined to be compiled';
		};
	}

	public function parseUntypedSyntaxCode(el:Array<TypedExpr>):Null<String>
	{
		if (el.length == 0)
			return "";

		var codeTemplate = switch (el[0].expr)
		{
			case TConst(TString(s)): s;
			default:
				throw new haxe.exceptions.ArgumentException("First argument to Syntax.code must be a string literal");
		}

		var args = el.slice(1).map(arg -> compileExpressionImpl(arg, 1));

		var result = StringTools.replace(codeTemplate, '{this}', "self");
		for (i in 0...args.length)
			result = StringTools.replace(result, '{$i}', args[i]);

		return result;
	}
}
#end

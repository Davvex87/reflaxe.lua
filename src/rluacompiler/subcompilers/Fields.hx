package rluacompiler.subcompilers;

#if (macro || rlua_runtime)
import reflaxe.DirectToStringCompiler;
import reflaxe.data.ClassFuncData;
import reflaxe.data.ClassVarData;
import reflaxe.data.EnumOptionData;
import reflaxe.helpers.ArrayHelper;
import haxe.macro.Type;

using reflaxe.helpers.TypedExprHelper;
using StringTools;

class Fields extends SubCompiler
{
	private function indent(depth:Int):String
	{
		return [for (_ in 0...depth) "\t"].join("");
	}

	private function indentLines(str:String, depth:Int):String
	{
		if (depth == 0)
			return str;
		var lines = str.split("\n");
		return lines.map(line -> line.length > 0 ? indent(depth) + line : line).join("\n");
	}

	public function compileStaticImpl(varf:ClassVarData):Null<String>
	{
		var output = "";
		var expr = varf.expr;
		if (expr != null)
			output += main.expressionsSubCompiler.compileExpressionImpl(cast {
				expr: TBinop(OpAssign, {
					expr: TIdent('${varf.classType.name}${main.expressionsSubCompiler.getSafeIdent(varf.field.name, true)}'),
					t: expr.t,
					pos: expr.pos
				}, expr),
				t: expr.t,
				pos: expr.pos
			}, 0);
		return output + "\n";
	}

	public function compileFuncImpl(func:ClassFuncData):Null<String>
	{
		if (func.field.isAbstract)
			return null;
		if (func.field.meta.has(":topLevelCode"))
			return null;

		var output = "";
		var argsStr = "";
		var clsName = func.classType.name;
		var funcName = func.field.name == "new" ? "__constructor" : func.field.name;

		var restArgs:Array<String> = [];

		for (arg in func.args)
		{
			var name = main.compileVarName(switch (arg.type)
			{
				case TAbstract(t, _) if (t.get().name == "Rest" && ArrayHelper.equals(t.get().pack, ["haxe"])):
					restArgs.push(arg.getName());
					"...";
				default:
					arg.getName();
			});
			argsStr += name + (func.args.indexOf(arg) < func.args.length - 1 ? ", " : "");
		}

		if (main.expressionsSubCompiler.needsStringLookup(funcName))
		{
			var selfArgs = isDotMethod(func) ? argsStr : (argsStr.length > 0 ? 'self, $argsStr' : "self");
			output += '${clsName}${main.expressionsSubCompiler.getSafeIdent(funcName, true)} = function(${selfArgs})\n\t';
		}
		else
			output += 'function ${clsName}${isDotMethod(func) ? "." : ":"}${funcName}(${argsStr})\n\t';

		var bodyCode = "";

		if (func.field.meta.has(":functionCode"))
		{
			var code = switch (func.field.meta.extract(":functionCode")[0].params[0].expr)
			{
				case EConst(CString(s)): s;
				case _: throw "Expected a string literal";
			};
			bodyCode = code;
		}
		else
		{
			if (func.expr != null)
				bodyCode = main.expressionsSubCompiler.compileExpressionImpl(func.expr, 0);
		}

		var defaultValInit = "";
		for (arg in func.args)
		{
			if (arg.expr != null && !arg.expr.isNullExpr())
			{
				var argName = main.compileVarName(arg.getName());
				var defaultExpr = main.expressionsSubCompiler.compileExpressionImpl(arg.expr, 0);
				defaultValInit += 'if (${argName} == nil) then ${argName} = ${defaultExpr}; end\n';
			}
		}
		bodyCode = defaultValInit + bodyCode;

		if (restArgs.length > 0)
			for (i in 0...restArgs.length)
				output += 'local ${restArgs[i]} = {...}\n\t';

		output += bodyCode.replace("\n", "\n\t") + '\n';
		output += 'end\n';

		return output;
	}

	public function isDotMethod(func:ClassFuncData):Bool
	{
		return func.isStatic || func.field.meta.has(":luaDotMethod");
	}
}
#end

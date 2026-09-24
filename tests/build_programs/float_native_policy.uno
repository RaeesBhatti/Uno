import "uno:float" as decimal
import "uno:string" as string

function parsed(text: String, expected: Float): Int {
  return decimal.parseFiniteDecimal(source: text, from: 0, to: string.utf8ByteLength(of: text)) == Some(expected) ? 1 : 0
}

export function main(): Int {
  let formatted = decimal.toString(of: 0.1) == "0.1" && decimal.toString(of: -0.0) == "0" && decimal.toString(of: 1e-6) == "0.000001" && decimal.toString(of: 1e-7) == "1e-7" && decimal.toString(of: 1e20) == "100000000000000000000" && decimal.toString(of: 1e21) == "1e+21" && decimal.toString(of: -1e-7) == "-1e-7" && decimal.toString(of: -1e20) == "-100000000000000000000" && decimal.toString(of: 0.000009999999999999999) == "0.000009999999999999999" && decimal.toString(of: 0.0000010000000000000002) == "0.0000010000000000000002" && decimal.toString(of: 9007199254740991.0) == "9007199254740991" && decimal.toString(of: 1000000000000000100.0) == "1000000000000000100" && decimal.toString(of: 999999999999999900000.0) == "999999999999999900000" && decimal.toString(of: 1.0000000000000002) == "1.0000000000000002" && decimal.toString(of: 1.234567890123456) == "1.234567890123456" && decimal.toString(of: 1.2345678901234567) == "1.2345678901234567" && decimal.toString(of: 5e-324) == "5e-324" && decimal.toString(of: 2.225073858507201e-308) == "2.225073858507201e-308" && decimal.toString(of: 2.2250738585072014e-308) == "2.2250738585072014e-308" && decimal.toString(of: 1.7976931348623155e308) == "1.7976931348623155e+308" && decimal.toString(of: 1.7976931348623157e308) == "1.7976931348623157e+308"
  let parsedFinite = parsed(text: "0.1", expected: 0.1) == 1 && parsed(text: "1.5e2", expected: 150.0) == 1 && parsed(text: "-0", expected: -0.0) == 1 && parsed(text: "5e-324", expected: 5e-324) == 1 && parsed(text: "2e-324", expected: 0.0) == 1 && parsed(text: "1.7976931348623157e308", expected: 1.7976931348623157e308) == 1
  let rejected = decimal.parseFiniteDecimal(source: "1e309", from: 0, to: 5) == None && decimal.parseFiniteDecimal(source: "1e999", from: 0, to: 5) == None && decimal.parseFiniteDecimal(
    source: "1.7976931348623159e308",
    from: 0,
    to: string.utf8ByteLength(of: "1.7976931348623159e308"),
  ) == None

  return formatted && parsedFinite && rejected ? 42 : 1
}

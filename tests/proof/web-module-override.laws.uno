import "uno:option"

export law someTruthy(value: Int):
  option.toBool(of: Some(value)) == true

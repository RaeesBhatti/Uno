function located(location: String): Int { if (location == "") { return 1 }
return 0 }
export   function main(): Int { let location = "https://example.invalid/"   
return located(location: location) }

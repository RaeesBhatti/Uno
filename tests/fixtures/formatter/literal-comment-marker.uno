function located(location: String): Int { if (location == "") { panic("lost URL") }
return 0 }
export   function main(): Int { let location = "https://example.invalid/"   
return located(location: location) }

import "file:../../../examples/dashboard/contracts.uno" as contracts

export function main(): Int {
  return match contracts.invoiceForm(encoded: "customerId=customer-1&amount=12.99&status=pending") {
    Ok(value) => if (value.amount == 1299 && value.customerId == "customer-1"
      && contracts.statusText(value: value.status) == "pending") { produce 0 } else { produce 2 },
    Err(error) => panic("valid dashboard invoice form was rejected: " + error.message),
  }
}

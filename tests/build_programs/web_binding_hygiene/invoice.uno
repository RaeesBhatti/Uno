import "file:../../../examples/dashboard/contracts.uno" as contracts
import "uno:log"

type TestFailure = TestFailure(message: String)

function checks(): Result<Int, TestFailure> {
  return Ok(match contracts.invoiceForm(encoded: "customerId=customer-1&amount=12.99&status=pending") {
    Ok(value) => if (value.amount == 1299 && value.customerId == "customer-1"
      && contracts.statusText(value: value.status) == "pending") { produce 0 } else { produce 2 },
    Err(error) => try Err(TestFailure(message: "valid dashboard invoice form was rejected: " + error.message)),
  })
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}

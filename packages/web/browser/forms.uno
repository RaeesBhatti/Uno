// Optional, narrow browser host facts. Uno owns field decoding and validation.
export type FormError = FormError(message: String)
extern "./forms_shim.mjs" {
  function read as rawRead(
    formId: String,
    accepted: (value: String) => Result<String,FormError>,
    rejected: (value: String) => Result<String,FormError>,
  ): Result<String, FormError>
  function navigate as rawNavigate(url: String): void
}
export function read(formId: String): Result<String,FormError> {
  return rawRead(
    formId: formId,
    accepted: (value: String) => Ok(value),
    rejected: (message: String) => Err(FormError(message: message)),
  )
}
export function navigate(url: String): void {
  rawNavigate(url: url)
  return void
}

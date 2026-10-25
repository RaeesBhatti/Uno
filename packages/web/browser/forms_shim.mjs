export function read(formId, accepted, rejected) {
  try {
    const form = document.getElementById(formId);
    if (!(form instanceof HTMLFormElement)) throw new Error(`missing form ${formId}`);
    const fields = new URLSearchParams();
    for (const [name, value] of new FormData(form)) {
      if (typeof value !== "string") throw new Error(`file control ${name} is not a text field`);
      fields.append(name, value);
    }
    return accepted(fields.toString());
  } catch (error) {
    console.error("web.forms.read", formId, error);
    return rejected(String(error.message || error));
  }
}
export function navigate(url) { window.location.assign(url); }

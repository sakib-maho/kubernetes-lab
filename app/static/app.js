const button = document.querySelector("#visit-button");
const result = document.querySelector("#result");

button.addEventListener("click", async () => {
  button.disabled = true;
  result.textContent = "Contacting Redis…";
  try {
    const response = await fetch("/api/visits");
    if (!response.ok) throw new Error(`request failed (${response.status})`);
    const data = await response.json();
    result.textContent = `Redis has counted ${data.visits} visit${data.visits === 1 ? "" : "s"}.`;
  } catch (error) {
    result.textContent = error.message;
  } finally {
    button.disabled = false;
  }
});

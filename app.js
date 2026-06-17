const express = require("express");
const app = express();
const PORT = process.env.PORT || 8080;

app.get("/", (_req, res) => {
  res.json({
    servicio: "cloud-health-api",
    estado: "activo",
    timestamp: new Date().toISOString(),
    uptime: Math.floor(process.uptime()) + "s"
  });
});

app.get("/health", (_req, res) => {
  res.status(200).json({ status: "healthy" });
});

app.listen(PORT, () => {
  console.log(`API escuchando en puerto ${PORT}`);
});

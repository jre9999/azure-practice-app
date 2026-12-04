const express = require('express');

const app = express();

app.get('/', (_req, res) => {
  res.send(`Hello from Azure! Environment: ${process.env.APP_ENV || 'local'}`);
});

// Health probe endpoint used by App Service health check
app.get('/health', (_req, res) => res.json({ status: 'ok' }));

module.exports = app;

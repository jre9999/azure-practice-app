const app = require('./app');

// App Service injects PORT; default to 3000 locally
const port = process.env.PORT || 3000;
app.listen(port, () => console.log(`Listening on ${port}`));

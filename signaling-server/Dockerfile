FROM node:22-alpine
WORKDIR /app
COPY package.json ./
RUN npm install --omit=dev
COPY src ./src
EXPOSE 19821
ENV PORT=19821
CMD ["node", "src/server.mjs"]

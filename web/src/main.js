import { createApp } from 'vue'
import { ElMessage } from 'element-plus/es/components/message/index.mjs'
import { ElMessageBox } from 'element-plus/es/components/message-box/index.mjs'
import { ElLoading } from 'element-plus/es/components/loading/index.mjs'
import 'element-plus/es/components/message/style/css.mjs'
import 'element-plus/es/components/message-box/style/css.mjs'
import 'element-plus/es/components/loading/style/css.mjs'
import './styles/main.css'
import App from './App.vue'
import router from './router.js'

globalThis.ElMessage = ElMessage
globalThis.ElMessageBox = ElMessageBox
createApp(App).use(ElLoading).use(router).mount('#app')

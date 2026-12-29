<script setup>
import {computed,ref,watch} from 'vue'
import {matching,labelOf,axes} from '../products.js'
import {fmt} from '../domain.js'
import {Picture} from '@element-plus/icons-vue'
const props=defineProps({group:Object,images:Object,shop:Boolean,selection:Array})
const emit=defineEmits(['close','toggle','edit','detail','move','add'])
const picks=ref({})
watch(()=>props.group?.key,()=>picks.value={})
const rows=computed(()=>matching(props.group?.variants||[],picks.value))
const dimensions=computed(()=>axes.map(([key,label])=>({
  key,label,values:[...new Set(props.group?.variants.map(v=>v[key])||[])]
})).filter(d=>d.values.length>1))
const sum=key=>fmt(rows.value.reduce((total,v)=>total+(v[key]||0),0))
</script>
<template>
  <el-dialog :model-value="!!group" :title="group?.title" width="860px" align-center destroy-on-close
    class="variants-dialog" @close="emit('close')">
    <template v-if="group">
      <div class="variant-filters">
        <label v-for="{key,label,values} in dimensions" :key="key">{{label}}
          <select v-model="picks[key]">
            <option :value="undefined">全部</option>
            <option v-for="v in values" :value="v" :key="v">{{v||'标准款'}}</option>
          </select>
        </label>
        <button v-if="rows.length!==group.variants.length" @click="picks={}">重置</button>
        <button v-if="!shop&&!group.variants[0].private_owner_id" class="add" @click="emit('add',group)">新增规格</button>
      </div>
      <div class="variant-totals">
        <span>{{rows.length}} 个规格</span>
        <span v-if="!shop">实存 {{sum('on_hand')}}</span>
        <span>{{shop?'申领预留':'预留'}} {{sum(shop?'shop_reserved':'reserved')}}</span>
        <b>可用 {{sum('available')}}</b>
      </div>
      <div class="variants-scroll">
        <div v-for="i in rows" :key="i.id" class="variant-row">
          <div class="v-item">
            <el-checkbox v-if="!shop&&i.active" :model-value="selection.includes(i.id)" :aria-label="'选择'+i.name" @change="emit('toggle',i.id,$event)"/>
            <button class="v-photo" :aria-label="'编辑图片 '+i.name" @click="emit('edit',i)">
              <img v-if="images[i.image_key]" :src="images[i.image_key]" alt=""><Picture v-else/>
            </button>
            <div><b>{{labelOf(i)}}</b>
              <small v-if="shop">{{!i.active?'已停用':!i.shop_listed?'未上架':!i.shop_enabled?'暂停申领':'已上架 · 允许申领'}}</small>
              <small v-else>{{i.private_owner_id?'仅自己可见':!i.active?'已停用':i.for_prize?'可作奖品':'日常使用'}}</small>
            </div>
          </div>
          <div class="v-counts">
            <span v-if="!shop">实存 {{fmt(i.on_hand)}}</span>
            <span>{{shop?'申领预留':'预留'}} {{fmt(shop?i.shop_reserved:i.reserved)}}</span>
            <b :class="{minus:!i.available}">可用 {{fmt(i.available)}}</b>
          </div>
          <div class="v-links">
            <template v-if="!shop&&i.active">
              <button @click="emit('move','IN',i)">入库</button>
              <button :disabled="!i.available" @click="emit('move','OUT',i)">出库</button>
              <button @click="emit('move','COUNT',i)">盘点</button>
            </template>
            <button @click="emit('edit',i)">{{shop?'图片与设置':'编辑'}}</button>
            <button v-if="!shop" @click="emit('detail',i.id)">详情</button>
          </div>
        </div>
        <div v-if="!rows.length" class="no-match">没有这个组合，请更换筛选条件</div>
      </div>
    </template>
  </el-dialog>
</template>
<style scoped>
.variant-filters,.variant-filters label,.variant-totals,.v-counts,.v-links,.v-item,.variant-row{display:flex;align-items:center;gap:12px;font-size:14px}
.variant-filters{flex-wrap:wrap;margin:0 0 12px;gap:8px 16px}
.variant-filters label{gap:6px}
select{font:inherit;max-width:140px;padding:7px 10px;border:1px solid var(--line);border-radius:8px;background:white;color:var(--navy)}
.variant-filters button,.v-links button{color:var(--primary);font-weight:600;padding:7px 0}
.variant-filters .add{margin-left:auto;background:#edf4ff;border-radius:8px;padding:8px 12px}
.variant-totals{background:#edf4ff;padding:10px;border-radius:8px;flex-wrap:wrap;color:#375078}
.variant-totals b{color:var(--primary)}
.variants-scroll{max-height:54dvh;overflow:auto;overscroll-behavior:contain}
.variant-row{border-bottom:1px solid var(--line);padding:12px 6px;justify-content:space-between;flex-wrap:wrap}
.v-item{flex:1;min-width:185px;overflow-wrap:anywhere}
.v-item small{display:block;color:var(--muted);margin-top:3px}
.v-photo{flex:none;display:grid;place-items:center;background:#f2f6fc;color:#86a0c0;border-radius:7px;width:38px;height:38px}
.v-photo img{width:100%;height:38px;object-fit:contain}
.v-photo svg{width:20px}
.v-counts{color:var(--muted);font-size:14px;flex-wrap:wrap}
.v-counts>*{min-width:58px}
.v-counts b:not(.minus){color:var(--navy)}
.v-links{gap:12px}
.v-links button:disabled{color:var(--muted);opacity:.55}
.no-match{text-align:center;padding:32px;color:var(--muted)}
@media(max-width:700px){
.variant-totals{gap:8px;font-size:13px}
.variant-row{gap:6px;padding:12px 2px}
.v-item,.v-counts{flex-basis:100%}
.v-links{gap:18px}
.variants-scroll{max-height:48dvh}
}
</style>

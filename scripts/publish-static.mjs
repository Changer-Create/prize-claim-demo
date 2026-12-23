import { fileURLToPath } from 'node:url'
import { join, resolve, dirname, relative, sep } from 'node:path'
import { mkdirSync, realpathSync, readFileSync, readdirSync, copyFileSync } from 'node:fs'
import assert from 'node:assert/strict'

const root=realpathSync(fileURLToPath(new URL('..',import.meta.url)))
const source=join(root,'dist'),target=join(root,'system')
const cardPortal=readFileSync(join(root,'index.html'))
for (const dir of [source,target]) assert.equal(realpathSync(dir),dir)
const home=readFileSync(join(source,'index.html'),'utf8')
const main=home.match(/src="\/prize-claim-demo\/system\/(assets\/index-[\w-]+\.js)"/)?.[1]
assert.ok(main && home.includes('<title>文创库存管理</title>'),'unexpected base URL or missing entry')
const files=[]
for(const entry of readdirSync(source,{recursive:true,withFileTypes:true})){
  assert.ok(!entry.isSymbolicLink())
  if(entry.isDirectory()) continue
  const name=relative(source,join(entry.parentPath,entry.name)).split(sep).join('/')
  assert.match(name,/^(?:index\.html|box\.svg|stack\.webp|stickers\/[a-z]+\.webp|assets\/[\w.-]+\.(?:js|css))$/)
  files.push(name)
}
assert.ok(files.includes(main) && files.includes('stack.webp'))
assert.equal(files.filter(name=>name.startsWith('stickers/')).length,4)
// Retain previous hashed bundles for browsers with a cached entry point.
for(const name of [...files.filter(s=>s!=='index.html'),'index.html']){
  const dest=resolve(target,name)
  assert.ok(dest.startsWith(target+sep))
  mkdirSync(dirname(dest),{recursive:true})
  assert.equal(realpathSync(dirname(dest)),dirname(dest))
  copyFileSync(join(source,name),dest)
  assert.deepEqual(readFileSync(dest),readFileSync(join(source,name)))
}
assert.deepEqual(readFileSync(join(root,'index.html')),cardPortal)
console.log('Updated system/ with '+files.length+' verified files, entry '+main)

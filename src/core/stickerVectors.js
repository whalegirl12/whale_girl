'use strict';

/**
 * Local, explainable sticker retrieval.
 *
 * The vector is deliberately sparse and textual. It can be persisted as JSON,
 * rebuilt without a model, and inspected when a match is surprising. A normal
 * chat turn therefore never scans image bytes or asks an external service.
 */

const VECTOR_VERSION = 1;

const GROUP_WEIGHTS = Object.freeze({
  intent: 35,
  emotion: 20,
  tone: 15,
  action: 15,
  scene: 10,
  keyword: 5,
  text: 3,
});

const LIST_FIELDS = Object.freeze({
  emotion: 'emotion',
  intent: 'intent',
  tone: 'tone',
  action: 'action',
  useWhen: 'scene',
  avoidWhen: 'avoidScene',
  keywords: 'keyword',
  visibleText: 'text',
});

const GROUP_LABEL = Object.freeze({
  intent: '交流意图',
  emotion: '情绪',
  tone: '语气',
  action: '动作',
  scene: '适用场景',
  keyword: '关键词',
  text: '画面或配字',
  avoidScene: '避开场景',
});

// Queries often use the desired response rather than the user's own emotion.
// This vocabulary gives each phrase a stable field without another model call.
const VOCABULARY = Object.freeze({
  emotion: [
    '开心', '高兴', '快乐', '难过', '伤心', '委屈', '生气', '愤怒', '焦虑',
    '害羞', '惊喜', '疲惫', '心累', '无语', '尴尬', '紧张', '感动', '期待',
  ],
  intent: [
    '安慰', '鼓励', '庆祝', '祝贺', '夸奖', '道歉', '撒娇', '示爱', '想念',
    '陪伴', '关心', '打趣', '调侃', '吐槽', '拒绝', '同意', '感谢', '晚安',
    '加油', '安抚', '支持', '拥抱',
  ],
  tone: [
    '温柔', '热血', '强势', '俏皮', '可爱', '嘴硬', '认真', '冷淡', '幽默',
    '阴阳怪气', '夸张', '轻松', '治愈', '委屈巴巴',
  ],
  action: [
    '拥抱', '抱抱', '挥拳', '鼓掌', '比耶', '亲吻', '捶桌', '挥手', '托腮',
    '转身', '捂脸', '瞪眼', '抱臂', '落泪', '趴桌', '点赞',
  ],
  scene: [
    '放弃', '困难', '失败', '挫折', '道歉', '悲伤', '难过', '庆祝', '成功',
    '好消息', '告别', '晚安', '想睡', '被夸', '受委屈', '开玩笑', '正事',
  ],
});

const ALIAS_GROUPS = Object.freeze([
  ['放弃', '不想继续', '撑不住', '想放弃', '做不下去', '坚持不了'],
  ['拥抱', '抱抱', '抱紧', '贴贴', '别难过', '陪着你', '心疼', '安慰', '安抚'],
  ['鼓励', '加油', '冲', '别放弃', '振作', '继续努力'],
  ['庆祝', '成功', '考过', '赢', '完成', '搞定', '升职', '好消息'],
  ['夸奖', '厉害', '真棒', '优秀', '牛', '夸夸'],
  ['撒娇', '贴贴', '想你', '亲亲', '么么'],
  ['开心', '高兴', '哈哈', '笑死', '好耶', '太棒了'],
  ['难过', '悲伤', '伤心', '哭泣', '想哭', '低落'],
  ['生气', '愤怒', '火大', '气死', '烦死', '炸毛'],
  ['害羞', '脸红', '不好意思', '羞'],
  ['温柔', '轻声', '体贴', '暖心'],
  ['挥拳', '出拳', '打气', '冲拳'],
  ['鼓掌', '拍手', '点赞', '比赞'],
  ['比耶', '耶', '庆祝'],
  ['亲吻', '么么', '亲亲'],
  ['无语', '不知道说什么', '离谱', '问号'],
  ['疲惫', '心累', '累死', '没力气'],
]);

const SERIOUS_RE = /(失恋|分手|离婚|生病|住院|去世|被裁|裁员|失业|崩溃|抑郁|想哭|撑不住|难受|求助|出事|吵架|被欺负|严肃|道歉|对不起)/i;
const STICKER_REQUEST_RE = /(来|发|甩|丢|整).{0,5}(表情包?|表情|动图|贴纸|梗图)|表情包?来|要表情|看图选表情/i;
const HARD_VETO_RE = /(严肃|正事|别开玩笑|不要笑|正在道歉|认真道歉)/i;
const SOFT_RESPONSE_RE = /(安慰|安抚|陪伴|拥抱|抱抱|温柔|关心|支持|鼓励)/i;
const FEATURE_CACHE = new WeakMap();

function clean(value, max = 160) {
  return typeof value === 'string'
    ? value.normalize('NFKC').replace(/[\u0000-\u001f\u007f\u2028\u2029]/g, ' ')
      .replace(/\s+/g, ' ').trim().toLowerCase().slice(0, max)
    : '';
}

function canonical(term) {
  const value = clean(term, 80).toLowerCase();
  if (!value) return '';
  for (const group of ALIAS_GROUPS) {
    if (group.some(alias => value.includes(alias))) return group[0];
  }
  return value;
}

function list(value, max = 16) {
  if (!Array.isArray(value)) return [];
  return [...new Set(value.map(item => canonical(item)).filter(Boolean))].slice(0, max);
}

function tokens(value, max = 80) {
  const source = clean(value, 480).toLowerCase();
  if (!source) return [];
  const out = new Set();
  for (const match of source.match(/[a-z0-9]{2,}/g) || []) out.add(match);
  const cjk = source.replace(/[^\u3400-\u9fff]/g, ' ');
  for (const segment of cjk.split(/\s+/)) {
    if (!segment) continue;
    if (segment.length === 1) out.add(segment);
    for (let i = 0; i + 1 < segment.length; i += 1) out.add(segment.slice(i, i + 2));
  }
  return [...out].slice(0, max);
}

function addWeight(values, key, weight) {
  if (!key || !weight) return;
  values[key] = Number(((values[key] || 0) + weight).toFixed(6));
}

function normalizedGroup(terms, prefix, weight) {
  const unique = [...new Set(terms)];
  if (!unique.length) return [];
  const each = weight / unique.length;
  return unique.map(term => [prefix + ':' + term, each]);
}

function semanticTerms(value) {
  const source = clean(value, 480);
  const out = [];
  if (!source) return out;
  for (const [group, words] of Object.entries(VOCABULARY)) {
    for (const word of words) {
      if (source.includes(word)) out.push([group, canonical(word)]);
    }
  }
  for (const aliases of ALIAS_GROUPS) {
    if (!aliases.some(alias => source.includes(alias))) continue;
    const term = canonical(aliases[0]);
    const group = VOCABULARY.intent.includes(term) ? 'intent'
      : VOCABULARY.emotion.includes(term) ? 'emotion'
        : VOCABULARY.tone.includes(term) ? 'tone'
          : VOCABULARY.action.includes(term) ? 'action'
            : VOCABULARY.scene.includes(term) ? 'scene' : 'keyword';
    out.push([group, term]);
  }
  return out;
}

function prepareFeatures(metadata = {}) {
  const emotion = list(metadata.emotion);
  const intent = list(metadata.intent);
  const intentRaw = Array.isArray(metadata.intent)
    ? metadata.intent.map(term => clean(term, 80)).filter(Boolean)
    : [];
  const tone = list(metadata.tone);
  const action = list(metadata.action);
  const useWhen = list(metadata.useWhen);
  const avoidWhen = Array.isArray(metadata.avoidWhen) ? metadata.avoidWhen.map(t => clean(t, 56)).filter(Boolean) : [];
  const avoidWords = avoidWhen.flatMap(scene => tokens(scene)).filter(word =>
    word.length >= 2 && !/^(?:对方|正在|需要|场景|时候|真的|已经)$/.test(word));
  const rawIntent = Array.isArray(metadata.intent) ? metadata.intent.join(' ') : '';
  const rawActions = Array.isArray(metadata.action) ? metadata.action.join(' ') : '';
  const itemText = [
    metadata.summary,
    metadata.meaning,
    ...(Array.isArray(metadata.visibleText) ? metadata.visibleText : []),
    ...(Array.isArray(metadata.keywords) ? metadata.keywords : []),
    ...emotion,
    ...intent,
    ...tone,
    ...action,
    ...useWhen,
  ].join(' ').toLowerCase();
  const directComfort = intentRaw.some(term => /^(?:安慰|安抚|拥抱|抱抱)/.test(term))
    || (!intentRaw.length && /安慰|安抚|抱抱|拥抱/.test(metadata.meaning || ''));
  const offersComfort = intentRaw.some(term =>
    /^(?:安慰|鼓励|安抚|抱抱|拥抱)$/.test(term)
    || /(?:给|回应|提供|表达)(?:安慰|鼓励|支持)/.test(term));
  const offersCompany = intentRaw.some(term =>
    /^(?:陪伴|支持|关心|倾听)$/.test(term)
    || /(?:给|回应|提供|表达)(?:陪伴|支持|关心)/.test(term));
  return {
    emotion,
    intent,
    intentRaw,
    tone,
    action,
    useWhen,
    avoidWhen,
    avoidWords,
    rawIntent,
    rawActions,
    itemText,
    directComfort,
    offersComfort,
    offersCompany,
    hugsInPicture: action.includes('拥抱'),
    explicitHug: directComfort,
    celebratory: /庆祝|祝贺|太棒|好耶|比耶|欢呼|成功|好消息|升职|考过/.test(itemText),
    negativeWords: /难过|哭泣|委屈|崩溃|生气|嘲讽|打趣/.test(itemText),
    question: /问号|疑惑|没懂|没听懂/.test(itemText),
    aggressive: /(打趣|调侃|吐槽|炸毛|强势|阴阳怪气)/.test(
      [...intent, ...tone, ...action].join(' ')),
    soft: SOFT_RESPONSE_RE.test([...intent, ...tone].join(' ')),
  };
}

function featuresFor(metadata, vector) {
  let features = vector && FEATURE_CACHE.get(vector);
  if (!features) features = FEATURE_CACHE.get(metadata);
  if (!features) features = prepareFeatures(metadata);
  if (vector && !FEATURE_CACHE.has(vector)) FEATURE_CACHE.set(vector, features);
  if (metadata && typeof metadata === 'object') FEATURE_CACHE.set(metadata, features);
  return features;
}

function buildVector(metadata = {}) {
  const values = {};
  for (const [field, group] of Object.entries(LIST_FIELDS)) {
    const weight = GROUP_WEIGHTS[group] || 0;
    for (const [key, score] of normalizedGroup(list(metadata[field]), group, weight)) addWeight(values, key, score);
  }

  const summaryTokens = tokens(metadata.summary).map(canonical);
  const meaningTokens = tokens(metadata.meaning).map(canonical);
  for (const [key, score] of normalizedGroup([...summaryTokens, ...meaningTokens], 'text', GROUP_WEIGHTS.text)) {
    addWeight(values, key, score);
  }
  const inferred = semanticTerms([
    metadata.summary,
    metadata.meaning,
    ...(Array.isArray(metadata.visibleText) ? metadata.visibleText : []),
    ...(Array.isArray(metadata.keywords) ? metadata.keywords : []),
  ].join(' '));
  const byGroup = {};
  for (const [group, term] of inferred) {
    if (!byGroup[group]) byGroup[group] = [];
    byGroup[group].push(term);
  }
  for (const [group, groupTerms] of Object.entries(byGroup)) {
    // Free-text semantics are useful evidence, but rank below explicit tags.
    for (const [key, score] of normalizedGroup(groupTerms, group, (GROUP_WEIGHTS[group] || 0) * 0.65)) {
      addWeight(values, key, score);
    }
  }
  if (Object.keys(values).length) {
    addWeight(values, 'intensity:' + Math.max(1, Math.min(5, Number(metadata.intensity) || 3)), 1);
  }
  const vector = { version: VECTOR_VERSION, values };
  FEATURE_CACHE.set(vector, prepareFeatures(metadata));
  return vector;
}

function queryVector(text, context = '') {
  const current = clean(text, 1200);
  const previous = clean(context, 800);
  const query = STICKER_REQUEST_RE.test(current) ? [current, previous].filter(Boolean).join('\n') : current;
  const values = {};
  function addSource(source, factor) {
    if (!source) return;
    const negatedHappy = /(?:不|没|很难|并不)(?:太)?开心/.test(source);
    for (const [group, words] of Object.entries(VOCABULARY)) {
      const hits = words.filter(word => source.includes(word)
        && !(negatedHappy && group === 'emotion' && word === '开心'));
      for (const [key, score] of normalizedGroup(
        hits.map(canonical), group, GROUP_WEIGHTS[group] * factor)) {
        addWeight(values, key, score);
      }
    }
    if (negatedHappy) addWeight(values, 'emotion:难过', GROUP_WEIGHTS.emotion * factor);
    for (const group of ALIAS_GROUPS) {
      if (!group.some(alias => source.includes(alias))) continue;
      const field = VOCABULARY.intent.includes(group[0]) ? 'intent'
        : VOCABULARY.emotion.includes(group[0]) ? 'emotion'
          : VOCABULARY.tone.includes(group[0]) ? 'tone'
            : VOCABULARY.action.includes(group[0]) ? 'action'
              : VOCABULARY.scene.includes(group[0]) ? 'scene' : 'keyword';
      addWeight(values, field + ':' + group[0], (GROUP_WEIGHTS[field] || 0) * factor);
    }
    for (const [key, score] of normalizedGroup(
      tokens(source).map(canonical), 'text', GROUP_WEIGHTS.text * factor)) {
      addWeight(values, key, score);
    }
  }
  // The current turn carries the decision. Recent context only resolves ambiguity.
  addSource(current, 1);
  const currentHasIntent = Object.keys(values).some(key => !key.startsWith('text:'));
  if (!currentHasIntent && STICKER_REQUEST_RE.test(current)) addSource(previous, 0.3);
  const groupCounts = {};
  for (const key of Object.keys(values)) {
    const separator = key.indexOf(':');
    if (separator < 0) continue;
    const group = key.slice(0, separator);
    groupCounts[group] = (groupCounts[group] || 0) + 1;
  }
  return {
    version: VECTOR_VERSION,
    values,
    text: query,
    current,
    currentTokens: tokens(current).map(canonical),
    textTokens: tokens(query).map(canonical),
    currentHasIntent,
    groupCounts,
    character: current.match(/大肥鱼/)?.[0],
    caption: current.match(/(?:写着|配字是|文字是|写有)[「“"]?([a-z0-9]+(?: +[a-z0-9]+)*)/i)?.[1],
    needsComfort: /不太?开心|心情不好|失恋|分手|我(?:已经)?很难过|好难过|求安慰|安慰我|需要安慰|想要安慰|想哭|我很伤心/.test(current),
    currentSerious: SERIOUS_RE.test(current),
    hardVeto: HARD_VETO_RE.test(query),
    currentHug: /拥抱|抱抱|贴贴/.test(current),
    currentPunch: /挥拳/.test(current),
    currentPraise: /夸/.test(current),
    currentComfort: /我需要.{0,4}(?:安慰|鼓励|陪伴)|求安慰|想要安慰|失恋|分手|我(?:已经)?很难过|很难过|好难过|很委屈|想哭|伤心/.test(current),
    currentCelebration: /庆祝|祝贺|成功|好消息|升职|考过|赢了|搞定/.test(current),
    currentNoJoke: /不要打趣|别开玩笑|不要发庆祝|不要庆祝|很难过/.test(current),
    currentApology: /道歉/.test(current),
    currentQuestion: /问号|疑惑|没懂|没听懂/.test(current),
    nonStickerTask: /天气|温度|几点|日期|汇率|新闻|帮我查|搜索一下|查一下/.test(current),
    stickerRequest: STICKER_REQUEST_RE.test(current),
    negatedHappy: /(?:不|没|很难|并不)(?:太)?开心/.test(current),
  };
}

function dotGroup(a, b, prefix) {
  let hit = 0;
  const left = new Set();
  const right = new Set();
  for (const key of Object.keys(a)) if (key.startsWith(prefix + ':')) left.add(key);
  for (const key of Object.keys(b)) if (key.startsWith(prefix + ':')) right.add(key);
  for (const key of left) if (right.has(key)) hit++;
  return { hit, query: left.size, item: right.size };
}

function overlapsTerms(terms, queryTokens) {
  return terms.filter(term =>
    queryTokens.some(token => token.includes(term) || term.includes(token)));
}

function scoreItem(item, query, recent) {
  const metadata = item.metadata && typeof item.metadata === 'object' ? item.metadata : {};
  if (metadata.enabled === false) return null;
  if (!metadata.source || metadata.source === 'pending') return null;
  const vectorValues = item.vector && item.vector.values
    ? item.vector.values
    : item.vector || buildVector(metadata).values;
  const features = featuresFor(metadata, item.vector);
  if (query.hardVeto && query.currentApology) return null;
  if (query.nonStickerTask && !query.stickerRequest) return null;
  if (query.negatedHappy && features.emotion.includes('开心') && !features.offersComfort) return null;
  const itemText = features.itemText;
  if (query.character && query.character !== item.label && !itemText.includes(query.character)) return null;
  if (query.currentPunch && !/挥拳|出拳|冲拳/.test(features.rawActions + ' ' + metadata.summary)) return null;
  if (query.caption && !clean(metadata.visibleText?.join(' '), 1000).includes(query.caption)) return null;
  if (query.needsComfort && !features.directComfort && !features.offersCompany) return null;
  if (query.needsComfort && !query.currentComfort) {
    // 只按给予安慰的意图响应，不能把求安慰的图当成安慰。
    if (features.celebratory && !features.directComfort) return null;
  }
  const exactText = query.currentTokens.filter(token =>
    token.length >= 2 && itemText.includes(token) && !(query.negatedHappy && token === '开心'));
  if (query.negatedHappy) {
    const celebratory = [...features.emotion, ...features.intent, ...features.useWhen]
      .some(term => ['开心', '庆祝', '祝贺', '成功', '好消息'].includes(term))
      || /开心|庆祝|祝贺|成功|好消息/.test(itemText);
    if (celebratory && !features.offersComfort) return null;
  }
  let weighted = 0;
  let denominator = 0;
  const reasons = [];
  const groups = ['intent', 'emotion', 'tone', 'action', 'scene', 'keyword', 'text'];
  for (const group of groups) {
    const qCount = query.groupCounts[group] || 0;
    if (!qCount) continue;
    const overlap = dotGroup(query.values, vectorValues, group);
    if (!overlap.item) continue;
    const local = overlap.hit / Math.sqrt(overlap.query * overlap.item);
    weighted += local * GROUP_WEIGHTS[group];
    denominator += GROUP_WEIGHTS[group];
    if (overlap.hit) reasons.push(GROUP_LABEL[group] + '相关');
  }
  if (!denominator) {
    if (!query.stickerRequest && !exactText.length) return null;
    reasons.push(exactText.length ? '文字或关键词匹配' : '明确索要表情');
  }
  let score = denominator ? (weighted / denominator) * 100 : (exactText.length ? 38 : 28);

  const label = clean(item.label || item.emotion, 40);
  if (label && query.text.includes(label)) {
    score += 28;
    reasons.push('指定分类「' + label + '」');
  }
  const actions = overlapsTerms(features.action, query.textTokens);
  if (actions.length) {
    score += 14;
    reasons.push('动作匹配：' + actions.slice(0, 3).join('、'));
  }
  if (query.currentPunch) {
    score += 26;
    reasons.push('动作匹配挥拳');
  }
  if (query.caption) {
    score += 40;
    reasons.push('配字匹配');
  }
  if (exactText.length) {
    score += Math.min(28, exactText.length * 14);
    reasons.push('文字或关键词匹配');
  }
  if (query.currentPraise && features.intent.includes('夸奖')) {
    score += 12;
    reasons.push('当前在求夸奖');
  }
  if (query.currentQuestion) {
    score += features.question ? 18 : -8;
    if (features.question) reasons.push('画面就是问号或疑惑');
  }
  if (query.currentHug && features.explicitHug) {
    score += 34;
    reasons.push('意图就是给拥抱');
  } else if (query.currentHug && features.hugsInPicture) {
    score += 8;
    reasons.push('当前在求拥抱');
  }
  if ((query.currentComfort || query.needsComfort) && (features.offersComfort || features.directComfort)) {
    score += 48;
    reasons.push('意图是安慰或鼓励');
  } else if (query.currentComfort && features.offersCompany) {
    score += 28;
    reasons.push('适合陪伴');
  }
  if (query.currentComfort && !features.offersComfort && !features.offersCompany
      && features.negativeWords) {
    score -= 30;
    reasons.push('不回应此刻的难过');
  }
  if ((query.currentSerious || query.currentComfort)
      && features.celebratory && !query.currentCelebration && !features.directComfort) return null;
  if (features.avoidWhen.some(scene => query.current.includes(scene)
    || /悲伤|难过|伤心/.test(scene) && /悲伤|难过|伤心|想哭/.test(query.current)
    || /道歉/.test(scene) && /道歉|对不起/.test(query.current)
    || /需要休息/.test(scene) && /需要休息|想休息/.test(query.current)
    ) || features.avoidWords.some(word => query.current.includes(word))) return null;

  if (query.currentSerious && features.aggressive && !features.soft) {
    score -= 35;
    reasons.push('严肃场景降低玩闹表情');
  } else if (query.currentSerious && features.soft) {
    score += 6;
    reasons.push('适合当前严肃场景');
  }
  if (query.hardVeto && !features.directComfort && !features.offersCompany) return null;
  if (query.currentSerious && features.aggressive && query.currentNoJoke) {
    return null;
  }

  if (recent.includes(item.hash)) {
    score -= 18;
    reasons.push('最近发过');
  }
  return {
    ...item,
    score: Math.max(0, Math.min(100, Math.round(score))),
    reasons: [...new Set(reasons)].slice(0, 4),
  };
}

function rank(items, text, { recent = [], context = '', strict = false } = {}) {
  const source = Array.isArray(items) ? items : [];
  const query = queryVector(text, context);
  if (!query.current || /不要打趣|别打趣|不要发表情|别发表情/.test(query.current)) return [];
  const recentHashes = Array.isArray(recent) ? recent.filter(Boolean).slice(-8) : [];
  const seen = new Set();
  const ranked = [];
  for (const item of source) {
    if (!item || !item.hash || seen.has(item.hash)) continue;
    const hit = scoreItem(item, query, recentHashes);
    if (hit && hit.score >= (strict ? 45 : 28)) {
      seen.add(item.hash);
      ranked.push(hit);
    }
  }
  if (!ranked.length && !strict && /^(?:请|麻烦)?(?:给我|帮我)?(?:发|来|甩|丢)(?:一?[个张]|点)?(?:表情包?|动图|贴纸|梗图)(?:试试看?|看看)?[吧呗嘛呀啊吗。！!？?~～]*$/.test(query.current)
      && !query.currentSerious && !query.hardVeto && !SERIOUS_RE.test(context)) {
    // 无指定主题的明确索图只选有含义、语气轻松的问候图。
    for (const item of source) {
      const m = item?.metadata;
      if (!m || !item.hash || seen.has(item.hash) || !m.source || m.source === 'pending' || m.enabled === false) continue;
      if (!/打招呼|问好|挥手|微笑|比耶|张开双臂/.test([m.intent, m.action, m.meaning].join(' '))) continue;
      if (featuresFor(m, item.vector).aggressive) continue;
      seen.add(item.hash);
      ranked.push({ ...item, score: recentHashes.includes(item.hash) ? 28 : 32, reasons: ['未指定主题，选轻松的表情'] });
    }
  }
  ranked.sort((a, b) =>
    b.score - a.score
    || String(a.label || '').localeCompare(String(b.label || ''), 'zh-CN')
    || String(a.id || '').localeCompare(String(b.id || ''), 'zh-CN'));
  return ranked.slice(0, 3);
}

function vectorize(value) {
  if (value && typeof value === 'object' && !Array.isArray(value)) {
    const built = buildVector(value);
    FEATURE_CACHE.set(built.values, FEATURE_CACHE.get(built));
    return built.values;
  }
  return queryVector(value, '').values;
}

function cosine(left, right) {
  if (!left || !right || typeof left !== 'object' || typeof right !== 'object') return 0;
  let dot = 0;
  let leftNorm = 0;
  let rightNorm = 0;
  for (const [key, weight] of Object.entries(left)) {
    const value = Number(weight) || 0;
    leftNorm += value * value;
    const other = Number(right[key]) || 0;
    dot += value * other;
  }
  for (const weight of Object.values(right)) {
    const value = Number(weight) || 0;
    rightNorm += value * value;
  }
  return leftNorm && rightNorm ? dot / Math.sqrt(leftNorm * rightNorm) : 0;
}

module.exports = {
  VECTOR_VERSION, VOCABULARY, GROUP_WEIGHTS, buildVector, cosine, queryVector, rank, tokens, vectorize,
};

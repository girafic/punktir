;; Replays the changes from test/remote_file_test.dart with Penpot's own code, the
;; way `update-file` does it on the server: decode, apply, check. Afterwards the
;; same state as in the editor has to be there.
;;
;; Runs in the folder `common` of Penpot: clojure -M check.clj <folder with JSON>
(ns check
  (:require
   [app.common.data :as d]
   [app.common.features :as cfeat]
   [app.common.files.changes :as cpc]
   [app.common.files.validate :as val]
   [app.common.json :as json]
   [app.common.schema :as sm]
   [app.common.types.color :as ctcl]
   [app.common.types.component :as ctc]
   [app.common.types.page :as ctp]
   [app.common.types.shape :as cts]
   [app.common.types.typography :as cty]
   [app.common.uuid :as uuid]
   [clojure.java.io :as io]
   [clojure.string :as str]))

(defn- decoder [schema] (sm/decoder schema sm/json-transformer))

(def decode-page (decoder ctp/schema:page))
(def decode-shape (decoder cts/schema:shape))
(def decode-color (decoder ctcl/schema:library-color))
(def decode-typography (decoder cty/schema:typography))
(def decode-component (decoder ctc/schema:component))
(def decode-changes (decoder cpc/schema:changes))

(def features (conj cfeat/default-features "components/v2"))

(defn- index-by-id [items]
  (into {} (map (juxt :id identity)) items))

(defn- read-page [{:keys [meta shapes]}]
  (-> (decode-page meta)
      (dissoc :options :index)
      (assoc :objects (index-by-id (map #(dissoc (decode-shape %) :page-id) shapes)))))

(defn- read-data [id {:keys [pages colors typographies components]}]
  (let [pages (mapv read-page pages)]
    {:id           (uuid/uuid id)
     :options      {:components-v2 true}
     :pages        (mapv :id pages)
     :pages-index  (index-by-id pages)
     :colors       (index-by-id (map decode-color colors))
     :typographies (index-by-id (map decode-typography typographies))
     :components   (index-by-id (map decode-component components))}))

(defn- short-str [v]
  (let [s (pr-str v)]
    (if (> (count s) 200) (str (subs s 0 200) " …") s)))

(defn- same?
  "Whether two values say the same. The editor does not send 732 and 732.0 as a
  change, for Penpot it is the same number."
  [a b]
  (let [plain #(str/replace (pr-str %) #"(\d)\.0(?!\d)" "$1")]
    (or (= a b) (= (plain a) (plain b)))))

(defn- diff-maps
  "Differences of two maps as lines, empty values do not count."
  [label expected actual ignored]
  (let [clean    #(into {} (remove (fn [[k v]] (or (nil? v) (contains? ignored k)))) %)
        expected (clean expected)
        actual   (clean actual)]
    (for [k (distinct (concat (keys expected) (keys actual)))
          :let [a (get expected k) b (get actual k)]
          :when (not (same? a b))]
      (str label " " k "\n      Editor: " (short-str a) "\n      Penpot: " (short-str b)))))

(defn- diff-data [expected actual]
  (concat
   (when (not= (:pages expected) (:pages actual))
     [(str "Pages " (:pages expected) " instead of " (:pages actual))])
   (for [id   (:pages expected)
         :let [a (get-in expected [:pages-index id])
               b (get-in actual [:pages-index id])]
         line (concat
               (diff-maps (str "Page " (:name a)) (dissoc a :objects) (dissoc b :objects) #{})
               (when (not= (set (keys (:objects a))) (set (keys (:objects b))))
                 [(str "Different layers on " (:name a))])
               (mapcat (fn [[id shape]]
                         (if (= id uuid/zero)
                           (diff-maps "Root" (select-keys shape [:shapes])
                                      (select-keys (get-in b [:objects id]) [:shapes]) #{})
                           (diff-maps (str (:type shape) " " (:name shape)) shape
                                      (get-in b [:objects id]) #{:page-id})))
                       (:objects a)))]
     line)
   (for [kind [:colors :typographies :components]
         :let [a (get expected kind) b (get actual kind)]
         id   (distinct (concat (keys a) (keys b)))
         line (diff-maps (str kind " " id) (get a id) (get b id) #{:modified-at :objects})]
     line)))

(defn- error-codes [errors]
  (into (sorted-map) (frequencies (map :code errors))))

(defn- check-case [file]
  (let [{:keys [id before after changes]}
        (json/decode (slurp file) :key-fn json/read-kebab-key)
        data     (d/without-nils (read-data id before))
        base     {:id (uuid/uuid id) :name "Case" :features features :revn 1 :data data}
        changes  (decode-changes changes)
        result   (update base :data #(d/without-nils (cpc/process-changes % changes)))
        damage   (error-codes (val/validate-file base {}))
        errors   (val/validate-file result {})
        ;; The server repairs damage that was there before itself.
        fresh    (remove #(contains? damage (:code %)) errors)]
    (val/validate-file-schema! result)
    (when (seq damage) (println "    already before:" damage))
    (concat
     (for [error fresh]
       (str (:code error) " " (:hint error) " " (get-in error [:shape :name])))
     (diff-data (read-data id after) (:data result)))))

(let [files  (->> (file-seq (io/file (first *command-line-args*)))
                  (filter #(str/ends-with? (.getName %) ".json"))
                  (sort-by #(.getName %)))
      failed (atom 0)]
  (doseq [file files]
    (println "CASE" (.getName file))
    (binding [cfeat/*current* features
              cfeat/*previous* features]
      (try
        (let [lines (doall (check-case file))]
          (when (seq lines)
            (swap! failed inc)
            (println "  DEVIATION" (count lines))
            (run! #(println "   " %) (take 12 lines))))
        (catch Throwable cause
          (swap! failed inc)
          (println "  ERROR" (ex-message cause))
          (println "   " (short-str (dissoc (or (ex-data cause) {}) ::sm/explain)))
          (when-let [explain (::sm/explain (ex-data cause))]
            (->> (try (sm/humanize-explain explain)
                      (catch Throwable _ (short-str explain)))
                 (str/split-lines)
                 (take 40)
                 (run! println)))
          (run! #(println "     " (str %)) (take 6 (.getStackTrace cause)))))))
  (println "RESULT" (count files) "cases," @failed "with findings")
  (shutdown-agents)
  (System/exit (if (and (seq files) (zero? @failed)) 0 1)))
